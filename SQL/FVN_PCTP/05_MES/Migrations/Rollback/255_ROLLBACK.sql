/* Rollback 255: bật lại trigger outbox. Muốn bù receipt phát sinh trong lúc tắt thì chạy lại 253. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58750,N'Rollback 255 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.TR_FVN_ProductionOutputReceipt_IfsOutbox',N'TR') IS NOT NULL
    ENABLE TRIGGER MES.TR_FVN_ProductionOutputReceipt_IfsOutbox ON MES.FVN_ProductionOutputReceipt;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='255';
GO
