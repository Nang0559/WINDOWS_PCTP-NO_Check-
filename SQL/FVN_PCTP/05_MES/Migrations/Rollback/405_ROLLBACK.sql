/* Rollback 405: restore the validators by re-running the two ALTER FUNCTION batches of migration 400.
   Refuse while reference tags exist, because they would fail the QR-v3-only trigger afterwards. */
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload LIKE N'FVN3R|%')
    THROW 68157,N'FVN3R handling units exist; reissue them before rolling back 405.',1;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='405';
GO
