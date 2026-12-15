/*
 Rollback 245. Run 246_ROLLBACK first.
 Removes only MES.vw_FVN_PartProductionReceiptDestination; 243/244 objects stay.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57995, N'Rollback 245 chỉ chạy trong FVN_PCTP.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
    RETURN;

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '246')
    THROW 57996, N'Chạy 246_ROLLBACK trước.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_PartProductionReceiptDestination', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_PartProductionReceiptDestination;

    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
