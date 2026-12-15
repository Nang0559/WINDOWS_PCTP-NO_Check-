/* Rollback 281: removes the growth snapshot objects. The captured history is lost; export MES.FVN_DataGrowthTable first if it is needed. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62950,N'Rollback 281 chỉ chạy trong FVN_PCTP.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_DataGrowthTrend',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_DataGrowthTrend;
IF OBJECT_ID(N'MES.usp_FVN_DataGrowth_Capture',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_DataGrowth_Capture;
IF OBJECT_ID(N'MES.FVN_DataGrowthTable',N'U') IS NOT NULL DROP TABLE MES.FVN_DataGrowthTable;
IF OBJECT_ID(N'MES.FVN_DataGrowthRun',N'U') IS NOT NULL DROP TABLE MES.FVN_DataGrowthRun;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='281';
GO
