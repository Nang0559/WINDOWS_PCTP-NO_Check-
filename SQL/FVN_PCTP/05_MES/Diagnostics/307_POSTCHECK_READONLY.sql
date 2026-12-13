/* READ ONLY. After migration 307: every listed procedure must show GUARDED and no remaining row-multiplying join. Run in FVN_PCTP. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60790,'Run in FVN_PCTP only.',1;
SELECT p.ProcName,
       CASE WHEN OBJECT_ID(p.ProcName,N'P') IS NULL THEN 'MISSING'
            WHEN x.d LIKE N'%THROW 60710%' THEN 'GUARDED' ELSE 'NOT GUARDED' END AS GuardStatus,
       CASE WHEN x.d LIKE N'%JOIN MES.FVN_HandlingUnitContent c2 ON c2.HandlingUnitId=e.HandlingUnitId%' THEN 'STILL MULTIPLIES' ELSE 'OK' END AS WipSumJoin
FROM (VALUES (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'),(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit'),
             (N'MES.usp_FVN_HandlingUnit_WipOpeningBalance'),(N'MES.usp_FVN_ComponentNgReturn_ReceiveWip'),
             (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit'),(N'MES.usp_FVN_WhVoucher_PostCarton')) p(ProcName)
CROSS APPLY (SELECT OBJECT_DEFINITION(OBJECT_ID(p.ProcName,N'P')) AS d) x
ORDER BY p.ProcName;
SELECT MigrationVersion,AppliedAtUtc FROM MES.FVN_SchemaMigration WHERE MigrationVersion='307';
