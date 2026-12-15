/*
 MultiLotHuReaderAudit.sql
 READ-ONLY diagnostic for WP2b / SQL Server 2016.
 Run in FVN_PCTP and retain every result set.

 This version is aligned with migration 308:
 - the old UNIQUE(HandlingUnitId) constraint is expected to be absent;
 - UNIQUE(HandlingUnitId, MaterialLotId) is the replacement;
 - MULTILOT_HU_MODE must remain BLOCK until every reader is READY/NOT_USED;
 - six posting procedures are reported individually, including their live definitions.

 No schema changes, DML, temp tables, or session-context changes are performed.
 The content aggregate reads MES.FVN_HandlingUnitContent; the remaining checks read metadata/configuration.
 Metadata visibility depends on VIEW DEFINITION and catalog permissions.
*/
SET NOCOUNT ON;
SET LOCK_TIMEOUT 5000;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60890,N'Run this diagnostic in FVN_PCTP only.',1;

DECLARE @ContentObjectId int=OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U');

SELECT DB_NAME() AS DatabaseName,SYSUTCDATETIME() AS CheckedAtUtc,
       CASE WHEN @ContentObjectId IS NULL THEN N'TABLE_MISSING' ELSE N'PRESENT' END AS ContentTable,
       N'READ_ONLY: no schema/data changes.' AS ExecutionMode;

IF @ContentObjectId IS NULL
    RETURN;

/* 1. Actual HU content invariant after migration 308. */
SELECT i.name AS IndexOrConstraintName,i.type_desc,i.is_unique,i.is_primary_key,
       CASE WHEN i.name=N'UQ_FVN_HandlingUnitContent_OneLot' THEN N'LEGACY_ONE_ROW_PER_HU'
            WHEN i.name=N'UQ_FVN_HandlingUnitContent_HuLot' THEN N'EXPECTED_ONE_ROW_PER_HU_AND_LOT'
            ELSE N'OTHER' END AS Purpose
FROM sys.indexes i
WHERE i.object_id=@ContentObjectId
  AND i.name IN(N'UQ_FVN_HandlingUnitContent_OneLot',N'UQ_FVN_HandlingUnitContent_HuLot')
ORDER BY i.name;

SELECT
    (SELECT COUNT(*) FROM sys.key_constraints k
     WHERE k.parent_object_id=@ContentObjectId AND k.name=N'UQ_FVN_HandlingUnitContent_OneLot') AS LegacyOneLotConstraintPresent,
    (SELECT COUNT(*) FROM sys.key_constraints k
     WHERE k.parent_object_id=@ContentObjectId AND k.name=N'UQ_FVN_HandlingUnitContent_HuLot') AS HuLotConstraintPresent,
    (SELECT COUNT(*) FROM sys.triggers tr
     WHERE tr.parent_id=@ContentObjectId AND tr.name=N'tr_FVN_HUContent_Guard' AND tr.is_disabled=0) AS ContentGuardTriggerEnabled;

SELECT h.HandlingUnitId,COUNT(*) AS ContentRows,COUNT(DISTINCT c.MaterialLotId) AS DistinctLots,
       COUNT(DISTINCT c.PartNo) AS DistinctParts,SUM(c.PackedQty) AS TotalPackedQty
FROM MES.FVN_HandlingUnitContent c
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
GROUP BY h.HandlingUnitId
HAVING COUNT(*)>1 OR COUNT(DISTINCT c.PartNo)>1
ORDER BY DistinctLots DESC,h.HandlingUnitId;

/* 2. Feature flag and registry: ALLOW is not safe while any A/B/C reader is GUARDED or REVIEW. */
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NOT NULL
BEGIN
    SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc
    FROM MES.FVN_HandlingUnitFeatureFlag
    WHERE FlagCode IN(N'MULTILOT_HU_MODE',N'LEGACY_HU_TRANSFORM_MODE')
    ORDER BY FlagCode;
END
ELSE
    SELECT N'MES.FVN_HandlingUnitFeatureFlag' AS MissingObject;

IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader',N'U') IS NOT NULL
BEGIN
    SELECT ReaderGroup,Status,COUNT(*) AS ReaderCount
    FROM MES.FVN_HandlingUnitMultiLotReader
    GROUP BY ReaderGroup,Status
    ORDER BY ReaderGroup,Status;

    SELECT ReaderName,ReaderGroup,Status,Evidence,UpdatedBy,UpdatedAtUtc
    FROM MES.FVN_HandlingUnitMultiLotReader
    ORDER BY ReaderGroup,Status,ReaderName;
END
ELSE
    SELECT N'MES.FVN_HandlingUnitMultiLotReader' AS MissingObject;

/* 3. Exact six WP2b procedures: presence, parameter contract, and suspicious one-LOT patterns. */
DECLARE @Target TABLE
(
    ProcName nvarchar(200) NOT NULL PRIMARY KEY,
    Workstream varchar(20) NOT NULL
);
INSERT @Target(ProcName,Workstream) VALUES
(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit','COMPONENT_ISSUE'),
(N'MES.usp_FVN_ComponentNgReturn_ReceiveWip','NG_RETURN'),
(N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit','REPLACEMENT'),
(N'MES.usp_FVN_HandlingUnit_WipOpeningBalance','WIP_OPENING'),
(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit','CONSUMPTION'),
(N'MES.usp_FVN_WhVoucher_PostCarton','WAREHOUSE_VOUCHER');

SELECT t.Workstream,t.ProcName,
       CASE WHEN o.object_id IS NULL THEN N'MISSING'
            WHEN m.definition IS NULL THEN N'DEFINITION_NOT_VISIBLE_OR_ENCRYPTED'
            ELSE N'PRESENT' END AS ObjectStatus,
       o.modify_date,
       LEN(m.definition) AS DefinitionLength,
       CASE WHEN m.definition LIKE N'%THROW 60710%' THEN 1 ELSE 0 END AS HasMultiLot60710Guard,
       CASE WHEN m.definition LIKE N'%FVN_HandlingUnitContent%' THEN 1 ELSE 0 END AS ReferencesContent,
       CASE WHEN m.definition LIKE N'%@LotId=c.MaterialLotId%' OR m.definition LIKE N'%@LotId = c.MaterialLotId%'
                  OR m.definition LIKE N'%@LotId=c2.MaterialLotId%' OR m.definition LIKE N'%@LotId = c2.MaterialLotId%'
            THEN 1 ELSE 0 END AS PossibleScalarLotAssignment,
       CASE WHEN m.definition LIKE N'%TOP(1)%' OR m.definition LIKE N'%TOP (1)%'
            THEN 1 ELSE 0 END AS ContainsTopOne,
       CASE WHEN m.definition LIKE N'%MIN(%MaterialLotId%' OR m.definition LIKE N'%MAX(%MaterialLotId%'
            THEN 1 ELSE 0 END AS AggregatesMaterialLotId,
       CASE WHEN m.definition LIKE N'%IdempotencyKey%' THEN 1 ELSE 0 END AS MentionsIdempotency,
       CASE WHEN m.definition LIKE N'%FVN_InventoryBalance%' THEN 1 ELSE 0 END AS ReadsInventoryBalance,
       CASE WHEN m.definition LIKE N'%FVN_HandlingUnitMaterialEvent%' THEN 1 ELSE 0 END AS ReadsOrWritesHuMaterialEvent,
       CASE WHEN m.object_id IS NOT NULL AND OBJECTPROPERTY(m.object_id,N'ExecIsAnsiNullsOn')=1 THEN 1 ELSE 0 END AS AnsiNullsOn,
       CASE WHEN m.object_id IS NOT NULL AND OBJECTPROPERTY(m.object_id,N'ExecIsQuotedIdentOn')=1 THEN 1 ELSE 0 END AS QuotedIdentifierOn
FROM @Target t
LEFT JOIN sys.objects o ON o.object_id=OBJECT_ID(t.ProcName,N'P')
LEFT JOIN sys.sql_modules m ON m.object_id=o.object_id
ORDER BY t.Workstream;

SELECT t.ProcName,p.parameter_id,p.name AS ParameterName,
       TYPE_NAME(p.user_type_id) AS ParameterType,p.max_length,p.precision,p.scale,p.is_output
FROM @Target t
JOIN sys.objects o ON o.object_id=OBJECT_ID(t.ProcName,N'P')
JOIN sys.parameters p ON p.object_id=o.object_id
ORDER BY t.ProcName,p.parameter_id;

/* 4. Full live definitions for the six procedures. This is the source of truth for WP2b,
      because historical migration files can be superseded by later ALTERs. */
SELECT t.Workstream,t.ProcName,m.definition AS LiveProcedureDefinition
FROM @Target t
LEFT JOIN sys.objects o ON o.object_id=OBJECT_ID(t.ProcName,N'P')
LEFT JOIN sys.sql_modules m ON m.object_id=o.object_id
ORDER BY t.Workstream;

/* 5. Reader inventory from live SQL module text and catalog dependencies.
      Direct catalog dependencies are reliable for statically bound references.
      Text mentions without a dependency can indicate dynamic SQL; C# inline SQL is not visible here. */
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(o.object_id))+N'.'+QUOTENAME(o.name) AS ModuleName,
       o.type_desc AS ObjectType,
       CASE WHEN d.referencing_id IS NOT NULL THEN N'CATALOG_DEPENDENCY'
            ELSE N'TEXT_MENTION_ONLY_DYNAMIC_SQL_CANDIDATE' END AS EvidenceType,
       LEN(m.definition) AS DefinitionLength,
       CASE WHEN m.definition LIKE N'%THROW 60710%' THEN 1 ELSE 0 END AS Has60710Guard,
       CASE WHEN m.definition LIKE N'%TOP(1)%' OR m.definition LIKE N'%TOP (1)%' THEN 1 ELSE 0 END AS ContainsTopOne,
       CASE WHEN m.definition LIKE N'%COUNT(*)%MaterialLotId%' OR m.definition LIKE N'%COUNT(DISTINCT%MaterialLotId%' THEN 1 ELSE 0 END AS LotCountPattern
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id=o.object_id
LEFT JOIN sys.sql_expression_dependencies d
  ON d.referencing_id=o.object_id AND d.referenced_id=@ContentObjectId
WHERE o.is_ms_shipped=0
  AND (d.referencing_id IS NOT NULL
       OR m.definition LIKE N'%FVN[_]HandlingUnitContent%')
ORDER BY EvidenceType,ObjectType,ModuleName;

/* 6. Foreign keys and triggers touching the content table. */
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(f.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(f.parent_object_id)) AS ChildTable,
       f.name AS ConstraintName,f.is_disabled AS IsDisabled,f.is_not_trusted AS IsNotTrusted
FROM sys.foreign_keys f
WHERE f.referenced_object_id=@ContentObjectId
ORDER BY ChildTable,ConstraintName;

SELECT tr.name AS TriggerName,tr.is_instead_of_trigger AS IsInsteadOf,
       tr.is_disabled AS IsDisabled,LEN(m.definition) AS DefinitionLength,
       m.definition AS TriggerDefinition
FROM sys.triggers tr
LEFT JOIN sys.sql_modules m ON m.object_id=tr.object_id
WHERE tr.parent_id=@ContentObjectId
ORDER BY tr.name;

/* 7. Idempotency uniqueness and posting table shape relevant to per-LOT split postings. */
IF OBJECT_ID(N'MES.FVN_WhComponentVoucherPosting',N'U') IS NOT NULL
BEGIN
    SELECT c.column_id,c.name AS ColumnName,TYPE_NAME(c.user_type_id) AS DataType,
           c.max_length,c.precision,c.scale,c.is_nullable
    FROM sys.columns c
    WHERE c.object_id=OBJECT_ID(N'MES.FVN_WhComponentVoucherPosting')
    ORDER BY c.column_id;

    SELECT i.name AS IndexName,i.is_unique,i.is_primary_key,
           ic.key_ordinal,c.name AS ColumnName
    FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
    JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
    WHERE i.object_id=OBJECT_ID(N'MES.FVN_WhComponentVoucherPosting')
      AND i.is_hypothetical=0
    ORDER BY i.name,ic.key_ordinal;
END;
