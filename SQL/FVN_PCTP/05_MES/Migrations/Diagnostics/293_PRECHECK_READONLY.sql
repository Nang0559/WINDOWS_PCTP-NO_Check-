/*
 Read-only precheck for migration 293.
 Run on FVN_PCTP before applying 293. This script does not change schema or data.
*/
SET NOCOUNT ON;

SELECT
    DB_NAME() AS DatabaseName,
    CONVERT(nvarchar(128),SERVERPROPERTY('ProductVersion')) AS SqlServerVersion,
    CONVERT(nvarchar(128),SERVERPROPERTY('Edition')) AS SqlServerEdition,
    compatibility_level AS CompatibilityLevel
FROM sys.databases
WHERE name=DB_NAME();

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN
    ('280','281','282','283','284','285','286','287','288','289','290','291','292','293')
ORDER BY TRY_CONVERT(int,MigrationVersion);

SELECT
    RequiredObject,
    CASE WHEN OBJECT_ID(RequiredObject, 'U') IS NULL THEN 'MISSING' ELSE 'OK' END AS ObjectStatus
FROM (VALUES
    (N'MES.FVN_SchemaMigration'),
    (N'MES.FVN_HandlingUnit'),
    (N'MES.FVN_HandlingUnitContent'),
    (N'MES.FVN_MaterialLot'),
    (N'MES.FVN_InventoryBalance'),
    (N'MES.FVN_InventoryTransaction'),
    (N'MES.FVN_ComponentLot'),
    (N'MES.FVN_ProductionOutputPalletVoucher'),
    (N'MES.FVN_ProductionOutputCarton')
) required(RequiredObject);

IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NOT NULL
BEGIN
    SELECT
        COUNT_BIG(*) AS HandlingUnitCount,
        SUM(CASE WHEN HandlingUnitStatus='OPEN' THEN CONVERT(bigint,1) ELSE 0 END) AS OpenCount,
        SUM(CASE WHEN HandlingUnitStatus='SEALED' THEN CONVERT(bigint,1) ELSE 0 END) AS SealedCount,
        SUM(CASE WHEN HandlingUnitStatus='SHIPPED' THEN CONVERT(bigint,1) ELSE 0 END) AS ShippedCount,
        SUM(CASE WHEN HandlingUnitStatus='VOID' THEN CONVERT(bigint,1) ELSE 0 END) AS VoidCount
    FROM MES.FVN_HandlingUnit;

    SELECT
        h.HandlingUnitStatus,
        COUNT_BIG(*) AS HuCount,
        SUM(CASE WHEN c.HandlingUnitId IS NULL THEN CONVERT(bigint,1) ELSE 0 END) AS WithoutContent
    FROM MES.FVN_HandlingUnit h
    LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
    GROUP BY h.HandlingUnitStatus
    ORDER BY h.HandlingUnitStatus;

    SELECT
        i.name AS IndexName,
        i.is_unique,
        i.type_desc,
        c.name AS ColumnName,
        ic.key_ordinal
    FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
    JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
    WHERE i.object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent')
    ORDER BY i.name,ic.key_ordinal;
END;

SELECT
    fk.name AS ForeignKeyName,
    OBJECT_SCHEMA_NAME(fk.parent_object_id) AS ChildSchema,
    OBJECT_NAME(fk.parent_object_id) AS ChildTable,
    COL_NAME(fkc.parent_object_id,fkc.parent_column_id) AS ChildColumn,
    OBJECT_SCHEMA_NAME(fk.referenced_object_id) AS ParentSchema,
    OBJECT_NAME(fk.referenced_object_id) AS ParentTable,
    COL_NAME(fkc.referenced_object_id,fkc.referenced_column_id) AS ParentColumn,
    fk.is_disabled,
    fk.is_not_trusted
FROM sys.foreign_keys fk
JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id=fk.object_id
WHERE fk.parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnit')
   OR fk.referenced_object_id=OBJECT_ID(N'MES.FVN_HandlingUnit')
   OR fk.parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent')
   OR fk.referenced_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent')
ORDER BY ParentSchema,ParentTable,ChildSchema,ChildTable,ForeignKeyName;

SELECT
    OBJECT_SCHEMA_NAME(d.referencing_id) AS ReferencingSchema,
    OBJECT_NAME(d.referencing_id) AS ReferencingObject,
    o.type_desc AS ReferencingType,
    d.referenced_schema_name AS ReferencedSchema,
    d.referenced_entity_name AS ReferencedObjectName,
    d.is_schema_bound_reference
FROM sys.sql_expression_dependencies d
JOIN sys.objects o ON o.object_id=d.referencing_id
WHERE d.referenced_id IN
    (OBJECT_ID(N'MES.FVN_HandlingUnit'),OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
   OR (d.referenced_schema_name='MES' AND d.referenced_entity_name IN
       ('FVN_HandlingUnit','FVN_HandlingUnitContent'))
ORDER BY ReferencingSchema,ReferencingObject;

IF OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NOT NULL
BEGIN
    SELECT
        COUNT_BIG(*) AS ComponentTemCount,
        SUM(CASE WHEN LEN(QrPayload)>120 THEN CONVERT(bigint,1) ELSE 0 END) AS QrLongerThanHuColumn
    FROM MES.FVN_ComponentLot;
END;

SELECT
    CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292')
         THEN 'READY_FOR_LEDGER_GATE' ELSE 'STOP_292_NOT_REGISTERED' END AS Migration293LedgerGate;
