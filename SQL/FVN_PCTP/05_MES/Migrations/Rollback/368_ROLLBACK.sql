/* Rollback 368: gỡ trigger khóa cờ legacy; cờ và chứng từ giữ nguyên. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 64850,N'Rollback 368 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='368') RETURN;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.tr_FVN_HUFeatureFlag_LegacyModeLocked',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_HUFeatureFlag_LegacyModeLocked;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='368';
COMMIT TRANSACTION;
