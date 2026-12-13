/* Read-only precheck for migration 297. No writes. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;
SELECT N'296_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'HU_WITH_MORE_THAN_ONE_PART' AS CheckName,HandlingUnitId,COUNT(DISTINCT PartNo) AS PartCount
FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(DISTINCT PartNo)>1;
SELECT N'HU_WITHOUT_LIFECYCLE_ROW' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);
SELECT N'LIFECYCLE_STATE_COUNT' AS CheckName,LifecycleState,COUNT_BIG(*) AS HuCount FROM MES.FVN_HandlingUnitLifecycle GROUP BY LifecycleState;
/* Modules that read HU content: review each for a one-row-per-HU assumption before Phase 3 creates multi-LOT HUs. */
SELECT N'MODULE_READS_HU_CONTENT' AS CheckName,OBJECT_SCHEMA_NAME(m.object_id)+N'.'+OBJECT_NAME(m.object_id) AS ModuleName,o.type_desc
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE m.definition LIKE N'%FVN_HandlingUnitContent%' AND OBJECT_NAME(m.object_id) NOT LIKE N'tr[_]FVN[_]HUContent[_]Guard'
ORDER BY ModuleName;
SELECT N'OLD_UNIQUE_ONE_LOT' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM sys.key_constraints WHERE name=N'UQ_FVN_HandlingUnitContent_OneLot') THEN N'PRESENT' ELSE N'ALREADY_REMOVED' END AS Result;
