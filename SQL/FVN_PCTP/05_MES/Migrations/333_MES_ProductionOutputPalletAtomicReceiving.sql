/*
 Migration 333: receive a complete production-output Pallet in one atomic warehouse transaction.
 A single pallet QR resolves every HU carton on that pallet. The application posts one canonical
 WIP -> FG MOVE per carton and marks every corresponding receipt POSTED inside the same UnitOfWork.
 The existing receipt lifecycle trigger transitions each HU to IN_STOCK when its receipt is posted.
 SQL Server 2016 RTM / compatibility 130.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59300,N'Migration 333 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='332')
    THROW 59301,N'Cần chạy migration 332 trước migration 333.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
    THROW 59302,N'Thiếu cấu trúc Pallet/Carton/HU/Receipt.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt
    @SiteCode nvarchar(30),
    @PalletQr nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'');
    IF @SiteCode=N'' OR @PalletQr IS NULL
        THROW 59303,N'SiteCode và QR Pallet là bắt buộc.',1;

    IF NOT EXISTS
    (
        SELECT 1
        FROM MES.FVN_ProductionOutputPallet p
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        WHERE v.SiteCode=@SiteCode AND p.QrPayload=@PalletQr
          AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
          AND v.HandedOverAtUtc IS NOT NULL
    )
        THROW 59304,N'Không tìm thấy Pallet đã bàn giao hợp lệ trong Site này.',1;

    SELECT v.VoucherNo AS [Phiếu],
           p.PalletNo AS [Pallet],
           p.QrPayload AS PalletQrPayload,
           sm.LocationNo AS [Kho nhận],
           v.PartNo AS [Mã SP],
           ml.LotNo AS [LOT],
           c.CartonId,
           c.CartonNo AS [Thùng],
           h.ContainerCode AS [Mã HU],
           h.QrPayload AS CartonQrPayload,
           h.HandlingUnitStatus AS [Trạng thái HU],
           lc.LifecycleState AS [Vòng đời HU],
           c.PlannedQty AS [SL tem HU],
           c.ReceivedQty AS [SL đã nhập],
           CAST(c.PlannedQty-c.ReceivedQty AS decimal(19,6)) AS RemainingQty,
           CAST(CASE WHEN c.ReceivedQty>=c.PlannedQty THEN 1 ELSE 0 END AS bit) AS IsReceived
    FROM MES.FVN_ProductionOutputPallet p
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=v.SiteCode AND ml.PartNo=v.PartNo AND ml.MaterialLotId=v.MaterialLotId
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId
        AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        AND a.IsActive=1 AND a.AreaCode='FG'
    JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    WHERE v.SiteCode=@SiteCode AND p.QrPayload=@PalletQr
      AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
      AND v.HandedOverAtUtc IS NOT NULL
    ORDER BY c.CartonNo;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='333')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('333',N'Atomic FG warehouse receipt by Pallet QR; transition all carton HUs');
GO
