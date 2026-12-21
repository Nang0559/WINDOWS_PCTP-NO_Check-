/* Sửa sổ migration: hai migration của tôi (đặt nhầm số 372/373) đã ghi vào MES.FVN_SchemaMigration và chặn migration THẬT cùng số của repo
   (372_MES_HandlingUnitSameLotPartialMerge, 373_MES_UnifiedHandlingUnitSplitMergePermissions: cả hai bắt đầu bằng IF EXISTS(... ledger) RETURN).
   Script này chỉ đổi số của đúng hai dòng có TÊN do tôi đặt; dòng 372/373 thật của repo (nếu có) giữ nguyên. Chạy TRƯỚC khi chạy 372/373 thật. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65400,N'Chỉ chạy trên FVN_PCTP.',1;
BEGIN TRANSACTION;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='389')
    UPDATE MES.FVN_SchemaMigration SET MigrationVersion='389'
    WHERE MigrationVersion='372' AND MigrationName=N'Multi-LOT HU fixes: FG carton balance, HU label, delivery confirm';
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='390')
    UPDATE MES.FVN_SchemaMigration SET MigrationVersion='390'
    WHERE MigrationVersion='373' AND MigrationName=N'Multi-LOT HU: Post coverage guard, Pick single-lot, reader registry';
COMMIT;
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('372','373','389','390') ORDER BY MigrationVersion;
/* Kết quả mong đợi: 372 và 373 KHÔNG còn (hoặc mang tên của repo nếu đã chạy thật), 389/390 mang tên "Multi-LOT HU ...".
   Sau đó chạy theo thứ tự: 372_MES_HandlingUnitSameLotPartialMerge -> 373_MES_UnifiedHandlingUnitSplitMergePermissions -> (374..388 nếu chưa chạy) -> 389 -> 390.
   389/390 chạy lại an toàn (đã có marker trong procedure). */
