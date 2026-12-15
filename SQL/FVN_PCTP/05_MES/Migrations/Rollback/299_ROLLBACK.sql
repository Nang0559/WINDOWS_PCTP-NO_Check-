/*
 Guarded rollback entry point for migration 299.
 This file deliberately performs NO DDL or DML.
 Rollback 299 is intentionally fail-closed: migration 299 changes physical HU state and operation-posting procedures/triggers; no trusted pre-migration module-definition and row-state snapshot is stored.
 Restore only from a verified pre-migration database backup, or prepare a forward repair
 after comparing the live definitions and data against an approved audit snapshot.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60109,N'Chỉ chạy kiểm tra rollback trong FVN_PCTP.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
BEGIN
    PRINT N'Migration 299 chưa được ghi nhận; không có thao tác rollback.';
    RETURN;
END;

THROW 60119,N'ROLLBACK BLOCKED: 299_MES_HandlingUnitPhysicalStatusAndOperationPosting. Không có snapshot/audit đáng tin cậy để phục hồi trạng thái trước migration. Không tự ý DROP/ALTER hoặc suy đoán dữ liệu cũ. Hãy restore backup đã xác minh hoặc dùng forward-fix có kiểm soát.',1;
