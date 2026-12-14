/*
 READ ONLY. Evidence for lifting the Phase 1 rule "one HU = one PartNo + one MaterialLot" (migration 297/300: multi-LOT is
 deferred "until every legacy reader is upgraded"). Run in FVN_PCTP. Not executed on SQL Server by the author.
   M1  Is the one-LOT constraint still in place, and the legacy-transform mode / Phase 1 control rows.
   M2  Any HU that already has more than one content row (expected 0 while the constraint exists).
   M3  SQL modules that read HU content or the current-HU view = the readers to review before the constraint is relaxed.
       A module that joins HandlingUnitContent and does not group by MaterialLotId will double-count quantity on a multi-LOT HU.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60690,'Run in FVN_PCTP only.',1;

SELECT kc.name AS ConstraintName, 'PRESENT' AS Status
FROM sys.key_constraints kc
WHERE kc.parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent') AND kc.name=N'UQ_FVN_HandlingUnitContent_OneLot'
UNION ALL
SELECT N'UQ_FVN_HandlingUnitContent_OneLot','ABSENT'
WHERE NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent') AND name=N'UQ_FVN_HandlingUnitContent_OneLot');

IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NOT NULL
    EXEC(N'SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag ORDER BY FlagCode');
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NOT NULL
    EXEC(N'SELECT * FROM MES.FVN_HandlingUnitPhase1Control');

SELECT TOP 50 c.HandlingUnitId,COUNT(*) AS ContentRows,COUNT(DISTINCT c.MaterialLotId) AS Lots
FROM MES.FVN_HandlingUnitContent c
GROUP BY c.HandlingUnitId HAVING COUNT(*)>1 ORDER BY ContentRows DESC;

SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,o.type_desc,
       CASE WHEN m.definition LIKE N'%FVN[_]HandlingUnitContent%' THEN 1 ELSE 0 END AS ReadsContent,
       CASE WHEN m.definition LIKE N'%vw[_]FVN[_]HandlingUnitCurrent%' THEN 1 ELSE 0 END AS ReadsCurrentView,
       CASE WHEN m.definition LIKE N'%MaterialLotId%' THEN 1 ELSE 0 END AS MentionsMaterialLotId
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id=m.object_id
WHERE (m.definition LIKE N'%FVN[_]HandlingUnitContent%' OR m.definition LIKE N'%vw[_]FVN[_]HandlingUnitCurrent%')
  AND o.name NOT IN(N'vw_FVN_HandlingUnitCurrent')
ORDER BY o.type_desc,ModuleName;
