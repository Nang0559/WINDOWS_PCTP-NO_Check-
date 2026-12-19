/* Rollback 375: nới cột là tương thích ngược nên KHÔNG thu hẹp lại (thu hẹp sẽ cắt QR v3 và phải gỡ/dựng lại hash + index).
   Chỉ gỡ dấu migration khi mọi giá trị QR vẫn vừa độ rộng cũ (HU 120, lịch sử in 500); nếu đã có QR dài hơn thì dùng forward-fix. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66210,N'Rollback 375 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='375')
    THROW 66211,N'Migration 375 chưa được ghi nhận.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LEN(QrPayload)>120)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE LEN(QrPayloadSnapshot)>500)
    THROW 66212,N'ROLLBACK BLOCKED: đã có QR dài hơn độ rộng cũ (QR v3). Dùng forward-fix.',1;
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='375';
GO
