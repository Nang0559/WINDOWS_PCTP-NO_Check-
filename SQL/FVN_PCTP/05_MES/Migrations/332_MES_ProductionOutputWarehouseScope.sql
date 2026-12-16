/*
 Migration 332: FG production-output receiving worklist scoped by the user's warehouse grants.
 The application passes one authorized LocationNo per query (or NULL only for an unrestricted
 Site/Warehouse grant). The database always derives the destination from the production handover.
 SQL Server 2016 RTM / compatibility 130.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59200,N'Migration 332 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='331')
    THROW 59201,N'Cần chạy migration 331 trước migration 332.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
    THROW 59202,N'Thiếu nền phân chia sản lượng, phiếu bàn giao hoặc ánh xạ Slot/Location.',1;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'HandedOverAtUtc') IS NULL
    THROW 59203,N'Cần chạy migration 254/319 để có trạng thái bàn giao trên phiếu.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_WarehouseWorklist AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_WarehouseWorklist
    @SiteCode nvarchar(30),
    @LocationNo nvarchar(100)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @LocationNo=NULLIF(LTRIM(RTRIM(@LocationNo)),N'');
    IF @SiteCode=N'' THROW 59203,N'SiteCode là bắt buộc.',1;

    SELECT v.VoucherId,
           v.VoucherNo AS [Phiếu],
           v.QrPayload AS VoucherQrPayload,
           ml.LotNo AS [LOT],
           v.PartNo AS [Mã SP],
           v.CustomerNo AS [Khách hàng],
           sm.LocationNo AS [Kho nhận],
           v.DestinationSlotId,
           v.PlannedQty AS [SL bàn giao],
           l.ReceivedQty AS [SL đã nhập],
           CAST(l.Qty-l.ReceivedQty AS decimal(19,6)) AS [SL còn thiếu],
           COUNT(DISTINCT p.PalletId) AS [Số Pallet],
           COUNT(DISTINCT c.CartonId) AS [Số Carton],
           SUM(c.PlannedQty) AS [SL đóng gói],
           MAX(v.HandedOverAtUtc) AS [Thời điểm bàn giao],
           CAST(1 AS bit) AS [Đã bàn giao]
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l
      ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d
      ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=v.SiteCode AND ml.PartNo=v.PartNo AND ml.MaterialLotId=v.MaterialLotId
    JOIN dbo.FVN_SlotMesLocation sm
      ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId
     AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a
      ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
     AND a.IsActive=1 AND a.AreaCode='FG'
    LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
    WHERE v.SiteCode=@SiteCode
      AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
      AND v.HandedOverAtUtc IS NOT NULL
      AND l.Qty>l.ReceivedQty
      AND (@LocationNo IS NULL OR sm.LocationNo=@LocationNo)
    GROUP BY v.VoucherId,v.VoucherNo,v.QrPayload,ml.LotNo,v.PartNo,v.CustomerNo,
             sm.LocationNo,v.DestinationSlotId,v.PlannedQty,l.Qty,l.ReceivedQty
    ORDER BY MAX(v.HandedOverAtUtc),v.VoucherNo;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='332')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('332',N'Production output receiving worklist scoped by FG warehouse');
GO
