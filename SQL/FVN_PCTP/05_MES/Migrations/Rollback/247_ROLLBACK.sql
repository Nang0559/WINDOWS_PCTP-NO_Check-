/* Rollback 247: removes only MES.vw_FVN_FgReceiptWipDeductionCheck. */
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58015, N'Rollback 247 chỉ chạy trong FVN_PCTP.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.vw_FVN_FgReceiptWipDeductionCheck', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_FgReceiptWipDeductionCheck;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '247';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
