/*
 Rollback 251. Refuses to remove package identities after cartons have been generated.
 Generated pallet/carton QR identities must not be orphaned or silently deleted.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58350,N'Rollback 251 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton)
    THROW 58351,N'Đã phát hành carton HU. Không rollback xóa package; cần nghiệp vụ hủy/đối soát package trước.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet)
    THROW 58352,N'Đã phát hành pallet QR. Không rollback xóa package; cần nghiệp vụ hủy/đối soát package trước.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletVoucherResolve',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_PalletVoucherResolve;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild;
GO
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputPackagePrint',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputPackagePrint;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NOT NULL DROP TABLE MES.FVN_ProductionOutputCarton;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NOT NULL DROP TABLE MES.FVN_ProductionOutputPallet;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NOT NULL DROP TABLE MES.FVN_ProductionOutputPalletVoucher;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='251';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
