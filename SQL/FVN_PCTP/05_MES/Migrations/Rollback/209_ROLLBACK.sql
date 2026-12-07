/*
 Rollback of migration 209: drops MES.usp_FVN_LegacyInventory_RetirementGate and, if it holds no rows, MES.FVN_LegacyObjectArchive.
 Refuses to drop the archive table when it contains rows (migration 210 data) - restore with Rollback/210_ROLLBACK.sql first.
 Run in FVN_PCTP. NOT EXECUTED.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59690, 'Rollback 209 may run only in FVN_PCTP.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') THROW 59691, 'Rollback 210 first.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209') RETURN;
IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NOT NULL
   AND EXISTS (SELECT 1 FROM MES.FVN_LegacyObjectArchive)
    THROW 59692, 'MES.FVN_LegacyObjectArchive contains rows; keep it. Drop it manually only after confirming it is no longer needed.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_LegacyInventory_RetirementGate', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LegacyInventory_RetirementGate;
    IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NOT NULL DROP TABLE MES.FVN_LegacyObjectArchive;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '209';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
