/*
 Rollback of migration 195: drops usp_FVN_ComponentDemand_Reclassify. Demand lines already reclassified keep MAKE (not reverted).
 Run in FVN_PCTP. NOT EXECUTED.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 51950, 'Rollback 195 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '195') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemand_Reclassify;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '195';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
