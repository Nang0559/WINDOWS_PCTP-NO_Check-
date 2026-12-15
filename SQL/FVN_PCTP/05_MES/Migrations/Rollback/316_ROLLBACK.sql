/* Rollback 316: chỉ khi MULTILOT_HU_MODE=BLOCK. Đưa sổ reader về trạng thái trước 316. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61620,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='316') THROW 61621,N'Migration 316 chưa được ghi nhận.',1;
IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),'BLOCK')<>'BLOCK'
    THROW 61622,N'Đặt MULTILOT_HU_MODE=BLOCK trước khi rollback 316.',1;
BEGIN TRY
    BEGIN TRANSACTION;
    DROP TRIGGER MES.tr_FVN_HUContent_NoMultiLotProdCarton;
    DROP TRIGGER MES.tr_FVN_ProdOutCarton_NoMultiLot;
    DELETE MES.FVN_HandlingUnitMultiLotReader WHERE UpdatedBy=N'MIGRATION-316' AND Status='REVIEW'
        AND ReaderName IN(N'MES.usp_FVN_FgHU_Get',N'MES.usp_FVN_FgHU_LabelData',N'MES.usp_FVN_FgCombine_Pick',N'MES.usp_FVN_FgCombine_Targets',
                          N'MES.usp_FVN_Delivery_ScanAndAllocate',N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit');
    UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status='REVIEW',Evidence=NULL,UpdatedBy=N'ROLLBACK-316',UpdatedAtUtc=SYSUTCDATETIME()
    WHERE UpdatedBy=N'MIGRATION-316' AND Status='NOT_USED';
    UPDATE MES.FVN_HandlingUnitMultiLotReader
       SET Status='MULTILOT_READY',Evidence=N'Đọc 302: cân bằng, khớp nội dung và kiểm tra tem PRINTED theo từng (HU, LOT); không cần sửa.',
           UpdatedBy=N'ROLLBACK-316',UpdatedAtUtc=SYSUTCDATETIME()
    WHERE ReaderName=N'MES.usp_FVN_HandlingUnitOperation_Post' AND UpdatedBy=N'MIGRATION-316';
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='316';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
