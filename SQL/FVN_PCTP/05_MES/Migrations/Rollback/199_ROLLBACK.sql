/*
 Rollback of migration 199: drops dbo.TR_FVN_STOCKTP_NoQuantityWrite. No data was changed by 199, so nothing is reverted.
 Run in FVN_PCTP. NOT EXECUTED.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 51990, 'Rollback 199 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '199') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.TR_FVN_STOCKTP_NoQuantityWrite', N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_STOCKTP_NoQuantityWrite;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '199';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
