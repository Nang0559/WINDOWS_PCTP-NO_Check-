/* Rollback 246: removes only the map center hub view. */
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58005, N'Rollback 246 chỉ chạy trong FVN_PCTP.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.vw_FVN_PartDefaultLocationMapHub', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_PartDefaultLocationMapHub;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '246';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
