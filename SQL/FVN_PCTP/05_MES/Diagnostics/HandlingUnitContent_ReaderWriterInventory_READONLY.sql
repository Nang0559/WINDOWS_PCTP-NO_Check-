/*
 HandlingUnitContent_ReaderWriterInventory_READONLY.sql  (READ-ONLY diagnostic, SQL Server 2016 compatible)
 Purpose: the Phase 1 design (UNIFIED_HANDLING_UNIT_LIFECYCLE_PHASE1_DESIGN.md section 3) makes "inventory every SQL object that reads or
 writes MES.FVN_HandlingUnitContent" a precondition for ever allowing more than one LOT per HU. This script produces that inventory from the
 LIVE database instead of from migration files (the files also hold superseded definitions).
 Run in FVN_PCTP and keep every result set. Creates no objects, writes nothing, reads no business rows.
 Limits: dynamic SQL and C# inline SQL are invisible to the catalog; section 3 lists modules whose text mentions the table without a dependency row.
 The repository has no C# file that names the table directly (checked by text search), so application readers go through the procedures and views listed here.
*/
SET NOCOUNT ON;
SET LOCK_TIMEOUT 5000;

DECLARE @T int=OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U');
SELECT DB_NAME() AS DatabaseName,SYSUTCDATETIME() AS CheckedAtUtc,CASE WHEN @T IS NULL THEN 'TABLE_MISSING' ELSE 'PRESENT' END AS ContentTable,
       N'READ_ONLY: no schema/data changes are made by this script.' AS ExecutionMode;
IF @T IS NULL RETURN;

/* 1. The invariant today: constraint, guard trigger, and any HU that already violates it. */
SELECT (SELECT COUNT(*) FROM sys.indexes i WHERE i.object_id=@T AND i.name=N'UQ_FVN_HandlingUnitContent_OneLot' AND i.is_unique_constraint=1) AS OneLotConstraintPresent,
       (SELECT COUNT(*) FROM sys.triggers tr WHERE tr.parent_id=@T AND tr.name=N'tr_FVN_HUContent_Guard' AND tr.is_disabled=0) AS GuardTriggerEnabled,
       (SELECT COUNT(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) x) AS HusWithMoreThanOneContentRow,
       (SELECT COUNT(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(DISTINCT PartNo)>1) x) AS HusWithMoreThanOnePart,
       (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent) AS ContentRows;

/* 2. Every module with a catalog dependency on the table, direct or through up to two levels of views / functions / procedures.
      Depth 1 = names the table; depth 2-3 = reaches it only through another module (these are the readers a one-row assumption can hide in). */
;WITH dep AS
(
    SELECT d.referencing_id AS ObjectId,1 AS Depth,CONVERT(nvarchar(400),N'MES.FVN_HandlingUnitContent') AS ViaPath
    FROM sys.sql_expression_dependencies d WHERE d.referenced_id=@T AND d.referencing_class=1
    UNION ALL
    SELECT d.referencing_id,p.Depth+1,CONVERT(nvarchar(400),p.ViaPath+N' <- '+QUOTENAME(OBJECT_NAME(p.ObjectId)))
    FROM dep p
    JOIN sys.sql_expression_dependencies d ON d.referenced_id=p.ObjectId AND d.referencing_class=1
    WHERE p.Depth<3 AND d.referencing_id<>p.ObjectId
)
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(x.ObjectId))+N'.'+QUOTENAME(OBJECT_NAME(x.ObjectId)) AS ReferencingObject,o.type_desc AS ObjectType,x.MinDepth,
       CASE WHEN x.MinDepth=1 THEN N'DIRECT' ELSE N'THROUGH_OTHER_MODULE' END AS Reach,
       CASE WHEN x.MinDepth>1 THEN N'' ELSE
            CASE WHEN PATINDEX(N'%INSERT [A-Z.]%FVN_HandlingUnitContent%',s.Txt)>0 OR s.Txt LIKE N'%INSERT INTO MES.FVN_HandlingUnitContent%' OR s.Txt LIKE N'%INSERT MES.FVN_HandlingUnitContent%'
                      OR s.Txt LIKE N'%UPDATE MES.FVN_HandlingUnitContent%' OR s.Txt LIKE N'%DELETE FROM MES.FVN_HandlingUnitContent%'
                      OR s.Txt LIKE N'%DELETE MES.FVN_HandlingUnitContent%' OR s.Txt LIKE N'%MERGE MES.FVN_HandlingUnitContent%'
                 THEN N'WRITER (direct statement)'
                 WHEN s.Txt LIKE N'%INSERT%' OR s.Txt LIKE N'%UPDATE%' OR s.Txt LIKE N'%DELETE%' OR s.Txt LIKE N'%MERGE%' THEN N'POSSIBLE_WRITER (aliased UPDATE/DELETE or writes elsewhere)'
                 ELSE N'READER' END END AS UsageGuess,
       CASE WHEN s.Txt LIKE N'%TOP (1)%' OR s.Txt LIKE N'%TOP(1)%' OR s.Txt LIKE N'%OUTER APPLY%' THEN N'review: TOP(1)/APPLY near a one-row-per-HU assumption' ELSE N'' END AS OneRowHint,
       x.SamplePath AS ViaPathSample,LEN(m.definition) AS DefinitionLength
FROM (SELECT ObjectId,MIN(Depth) AS MinDepth,MIN(ViaPath) AS SamplePath FROM dep GROUP BY ObjectId) x
JOIN sys.objects o ON o.object_id=x.ObjectId AND o.is_ms_shipped=0
LEFT JOIN sys.sql_modules m ON m.object_id=x.ObjectId
CROSS APPLY (SELECT UPPER(REPLACE(REPLACE(ISNULL(m.definition,N''),N'[',N''),N']',N'')) AS Txt) s
ORDER BY x.MinDepth,o.type_desc,ReferencingObject;

/* 3. Modules that mention the table name but have no dependency row (dynamic SQL candidates). Review list only. */
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(m.object_id))+N'.'+QUOTENAME(OBJECT_NAME(m.object_id)) AS MentioningObject,o.type_desc AS ObjectType
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE o.is_ms_shipped=0
  AND PATINDEX(N'%FVN_HandlingUnitContent[^A-Za-z0-9_$#@]%',REPLACE(REPLACE(m.definition,N'[',N''),N']',N'')+N' ')>0
  AND NOT EXISTS(SELECT 1 FROM sys.sql_expression_dependencies d WHERE d.referencing_id=m.object_id AND d.referenced_id=@T)
ORDER BY ObjectType,MentioningObject;

/* 4. Other tables that foreign-key to the content table, and the DML triggers on it (a multi-row model would have to keep both valid). */
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(f.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(f.parent_object_id)) AS ChildTable,f.name AS ConstraintName,f.is_not_trusted AS IsNotTrusted
FROM sys.foreign_keys f WHERE f.referenced_object_id=@T ORDER BY ChildTable,ConstraintName;
SELECT tr.name AS TriggerName,tr.is_instead_of_trigger AS IsInsteadOf,tr.is_disabled AS IsDisabled,LEN(m.definition) AS DefinitionLength
FROM sys.triggers tr LEFT JOIN sys.sql_modules m ON m.object_id=tr.object_id WHERE tr.parent_id=@T ORDER BY tr.name;
