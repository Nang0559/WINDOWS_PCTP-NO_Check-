/*
 Migration 255: bỏ ngỏ việc gửi MOVE sang IFS (chưa có API).
 Tắt trigger tạo outbox của 253 để nhận kho không phụ thuộc phần tích hợp này.
 Giữ nguyên bảng, procedure và bản ghi outbox đã có.
 Bật lại khi có API: chạy lại 253 (tạo lại trigger đang bật và bù các receipt chưa có outbox).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58700,N'Migration 255 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='254')
    THROW 58701,N'Cần chạy migration 254 trước migration 255.',1;
IF OBJECT_ID(N'MES.TR_FVN_ProductionOutputReceipt_IfsOutbox',N'TR') IS NOT NULL
    DISABLE TRIGGER MES.TR_FVN_ProductionOutputReceipt_IfsOutbox ON MES.FVN_ProductionOutputReceipt;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='255')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('255',N'Production output: IFS send deferred, outbox trigger disabled');
GO
