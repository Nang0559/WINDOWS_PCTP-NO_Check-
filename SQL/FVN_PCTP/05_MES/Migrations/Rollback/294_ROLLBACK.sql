/*
 Guarded rollback entry point for migration 294.
 This file deliberately performs NO DDL or DML.
 Rollback 294 is intentionally fail-closed: migration 294 may have altered pre-existing print procedures and created label history; no trusted pre-migration module-definition snapshot is stored.
 Restore only from a verified pre-migration database backup, or prepare a forward repair
 after comparing the live definitions and data against an approved audit snapshot.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60104,N'Chỉ chạy kiểm tra rollback trong FVN_PCTP.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
BEGIN
    PRINT N'Migration 294 chưa được ghi nhận; không có thao tác rollback.';
    RETURN;
END;

THROW 60114,N'ROLLBACK BLOCKED: 294_MES_HandlingUnitLabelPrintWorkflow. Không có snapshot/audit đáng tin cậy để phục hồi trạng thái trước migration. Không tự ý DROP/ALTER hoặc suy đoán dữ liệu cũ. Hãy restore backup đã xác minh hoặc dùng forward-fix có kiểm soát.',1;
