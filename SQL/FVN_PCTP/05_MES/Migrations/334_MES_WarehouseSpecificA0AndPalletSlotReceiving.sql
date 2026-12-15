/*
 Migration 334: warehouse-specific A0 receiving and operator-selected FG rack slot.
 Each active FG warehouse gets its own RACK_A0 / Slot 1. Receipt defaults to that A0,
 while the operator may select another active, mapped FG slot in the same handed-over warehouse.
 Pallet scan and all-HU atomic receipt remain unchanged.
 SQL Server 2016 RTM / compatibility 130.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59400,N'Migration 334 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='333')
    THROW 59401,N'Cần chạy migration 333 trước migration 334.',1;
IF OBJECT_ID(N'dbo.FVN_Warehouse',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_Rack',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Slot',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Warehouse_SyncSlotLocations',N'P') IS NULL
    THROW 59402,N'Thiếu cấu trúc kho / Slot / Location để khởi tạo A0 theo từng kho.',1;
GO
DECLARE @Site nvarchar(30),@WarehouseId int,@RackId int,@SlotId int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT SiteCode,WarehouseId FROM dbo.FVN_Warehouse
    WHERE IsActive=1 AND AreaCode='FG' AND Name<>N'KHO_AO_NHAP_LOAT';
OPEN c; FETCH NEXT FROM c INTO @Site,@WarehouseId;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @RackId=NULL; SET @SlotId=NULL;
    SELECT @RackId=RackId FROM dbo.FVN_Rack
    WHERE SiteCode=@Site AND WarehouseId=@WarehouseId AND RackName=N'RACK_A0';
    IF @RackId IS NULL
    BEGIN
        INSERT dbo.FVN_Rack(SiteCode,WarehouseId,RackName,RackRowCount,ColumnCount,IsActive)
        VALUES(@Site,@WarehouseId,N'RACK_A0',1,1,1);
        SET @RackId=SCOPE_IDENTITY();
    END
    ELSE UPDATE dbo.FVN_Rack SET IsActive=1 WHERE SiteCode=@Site AND RackId=@RackId;

    SELECT @SlotId=SlotId FROM dbo.FVN_Slot
    WHERE SiteCode=@Site AND RackId=@RackId AND SlotNumber=1;
    IF @SlotId IS NULL
    BEGIN
        INSERT dbo.FVN_Slot(SiteCode,RackId,SlotNumber,IsOccupied,Capacity,Quantity,IsActive)
        VALUES(@Site,@RackId,1,0,999999999,0,1);
        SET @SlotId=SCOPE_IDENTITY();
    END
    ELSE UPDATE dbo.FVN_Slot SET IsActive=1 WHERE SiteCode=@Site AND SlotId=@SlotId;

    IF EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@Site AND SlotId=@SlotId AND IsActive=1 AND AreaCode<>'FG')
        THROW 59403,N'Slot RACK_A0 đang được gán vùng khác FG; cần đối soát cấu hình trước khi tiếp tục.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@Site AND SlotId=@SlotId)
        INSERT dbo.FVN_InventoryAreaSlot(SiteCode,SlotId,AreaCode,IsActive,CreatedBy)
        VALUES(@Site,@SlotId,'FG',1,N'MIGRATION:334');
    ELSE UPDATE dbo.FVN_InventoryAreaSlot SET AreaCode='FG',IsActive=1 WHERE SiteCode=@Site AND SlotId=@SlotId;

    EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode=@Site,@WarehouseId=@WarehouseId,@ActorCode=N'MIGRATION:334';
    FETCH NEXT FROM c INTO @Site,@WarehouseId;
END;
CLOSE c; DEALLOCATE c;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOutputReceipt',N'DestinationSlotId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputReceipt ADD DestinationSlotId int NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputReceipt') AND name=N'IX_FVN_OutputReceipt_DestinationSlot')
    CREATE INDEX IX_FVN_OutputReceipt_DestinationSlot ON MES.FVN_ProductionOutputReceipt(DestinationSlotId,ReceiptStatus) INCLUDE(CartonId,Qty,InventoryTransactionId);
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceivingSlots',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ReceivingSlots AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceivingSlots
    @SiteCode nvarchar(30),
    @PalletQr nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'');
    IF @SiteCode=N'' OR @PalletQr IS NULL THROW 59404,N'SiteCode và QR Pallet là bắt buộc.',1;

    SELECT target.SlotId,w.Name AS WarehouseName,r.RackName,target.SlotNumber,sm.LocationNo,
           CAST(CASE WHEN r.RackName=N'RACK_A0' AND target.SlotNumber=1 THEN 1 ELSE 0 END AS bit) AS IsA0,
           CASE WHEN r.RackName=N'RACK_A0' AND target.SlotNumber=1 THEN N'A0 (mặc định)'
                ELSE w.Name+N' / '+r.RackName+N' / Slot '+CONVERT(nvarchar(20),target.SlotNumber) END AS SlotDisplay
    FROM MES.FVN_ProductionOutputPallet p
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN dbo.FVN_Slot sourceSlot ON sourceSlot.SiteCode=v.SiteCode AND sourceSlot.SlotId=v.DestinationSlotId
    JOIN dbo.FVN_Rack sourceRack ON sourceRack.SiteCode=sourceSlot.SiteCode AND sourceRack.RackId=sourceSlot.RackId
    JOIN dbo.FVN_Warehouse sourceWh ON sourceWh.SiteCode=sourceRack.SiteCode AND sourceWh.WarehouseId=sourceRack.WarehouseId
    JOIN dbo.FVN_Rack r ON r.SiteCode=sourceWh.SiteCode AND r.WarehouseId=sourceWh.WarehouseId AND r.IsActive=1
    JOIN dbo.FVN_Slot target ON target.SiteCode=r.SiteCode AND target.RackId=r.RackId AND target.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=target.SiteCode AND a.SlotId=target.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
    JOIN dbo.FVN_SlotMesLocation sourceMap ON sourceMap.SiteCode=sourceSlot.SiteCode AND sourceMap.SlotId=sourceSlot.SlotId AND sourceMap.IsPrimary=1 AND sourceMap.IsActive=1
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=target.SiteCode AND sm.SlotId=target.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1 AND sm.LocationNo=sourceMap.LocationNo
    JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
    WHERE v.SiteCode=@SiteCode AND p.QrPayload=@PalletQr
      AND v.PackageStatus IN('READY_TO_PRINT','PRINTED') AND v.HandedOverAtUtc IS NOT NULL
      AND sourceWh.IsActive=1 AND sourceWh.AreaCode='FG'
    ORDER BY CASE WHEN r.RackName=N'RACK_A0' AND target.SlotNumber=1 THEN 0 ELSE 1 END,r.RackName,target.SlotNumber;
END;
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaim
    @SiteCode nvarchar(30),
    @VoucherOrPalletQr nvarchar(120),
    @CartonQr nvarchar(120),
    @ReceiveQty decimal(19,6),
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(180),
    @TargetSlotId int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @VoucherOrPalletQr=NULLIF(LTRIM(RTRIM(@VoucherOrPalletQr)),N'');
    SET @CartonQr=NULLIF(LTRIM(RTRIM(@CartonQr)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @@TRANCOUNT=0 THROW 58417,N'ReceiptClaim phải chạy trong UnitOfWork transaction cùng MOVE và ReceiptComplete.',1;
    IF @SiteCode=N'' OR @VoucherOrPalletQr IS NULL OR @CartonQr IS NULL
       OR @ReceiveQty IS NULL OR @ReceiveQty<=0 OR @ReceiveQty<>ROUND(@ReceiveQty,0)
       OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 58403,N'Site, QR phiếu/Pallet, QR thùng, số lượng nguyên dương, Actor và IdempotencyKey là bắt buộc.',1;

    DECLARE @ExistingReceiptId bigint, @ResolvedTargetSlotId int;
    SELECT @ExistingReceiptId=ReceiptId
    FROM MES.FVN_ProductionOutputReceipt WITH(UPDLOCK,HOLDLOCK)
    WHERE IdempotencyKey=@IdempotencyKey;
    IF @ExistingReceiptId IS NOT NULL
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt
                  WHERE ReceiptId=@ExistingReceiptId AND ReceiptStatus<>'POSTED')
            THROW 58419,N'Receipt idempotency key đang ở trạng thái chưa POSTED; cần đối soát trước khi retry.',1;
        IF NOT EXISTS
        (
            SELECT 1
            FROM MES.FVN_ProductionOutputReceipt r
            JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=r.DistributionLineId
            JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
            JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
            WHERE r.ReceiptId=@ExistingReceiptId AND r.Qty=@ReceiveQty
              AND v.SiteCode=@SiteCode AND h.QrPayload=@CartonQr
              AND (v.QrPayload=@VoucherOrPalletQr OR p.QrPayload=@VoucherOrPalletQr)
              AND (@TargetSlotId IS NULL OR COALESCE(r.DestinationSlotId,v.DestinationSlotId)=@TargetSlotId)
        )
            THROW 58416,N'IdempotencyKey đã được dùng cho một QR hoặc số lượng khác.',1;

        SELECT r.ReceiptId,r.ReceiptStatus,r.Qty,r.InventoryTransactionId,
               CAST(CASE WHEN r.ReceiptStatus='POSTED' THEN 1 ELSE 0 END AS bit) AS AlreadyPosted,
               v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,
               COALESCE(r.DestinationSlotId,v.DestinationSlotId) AS TargetSlotId,
               ct.PlannedQty-ct.ReceivedQty AS CartonRemainingQty,
               l.Qty-l.ReceivedQty AS LineRemainingQty
        FROM MES.FVN_ProductionOutputReceipt r
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=r.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=r.DistributionLineId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
        WHERE r.ReceiptId=@ExistingReceiptId;
        RETURN;
    END;

    DECLARE @VoucherId bigint,@LineId bigint,@CartonId bigint,@Site nvarchar(30),
            @Part nvarchar(100),@LotNo nvarchar(120),@MaterialLotId bigint,
            @SourceSlotId int,@LineQty decimal(19,6),
            @LineReceived decimal(19,6),@CartonQty decimal(19,6),@CartonReceived decimal(19,6),
            @HuStatus varchar(16),@PalletQr nvarchar(120);

    SELECT @VoucherId=v.VoucherId,@LineId=v.DistributionLineId,@CartonId=ct.CartonId,
           @Site=v.SiteCode,@Part=v.PartNo,@LotNo=ml.LotNo,@MaterialLotId=v.MaterialLotId,
           @SourceSlotId=d.SourceSlotId,@ResolvedTargetSlotId=COALESCE(@TargetSlotId,v.DestinationSlotId),
           @LineQty=l.Qty,@LineReceived=l.ReceivedQty,
           @CartonQty=ct.PlannedQty,@CartonReceived=ct.ReceivedQty,
           @HuStatus=h.HandlingUnitStatus,@PalletQr=p.QrPayload
    FROM MES.FVN_ProductionOutputPalletVoucher v WITH(UPDLOCK,HOLDLOCK)
    JOIN MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
      ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
      ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=v.MaterialLotId
    JOIN MES.FVN_ProductionOutputPallet p WITH(UPDLOCK,HOLDLOCK) ON p.VoucherId=v.VoucherId
    JOIN MES.FVN_ProductionOutputCarton ct WITH(UPDLOCK,HOLDLOCK) ON ct.PalletId=p.PalletId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
    WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
      AND v.QrPayload=@VoucherOrPalletQr AND h.QrPayload=@CartonQr;

    IF @VoucherId IS NULL
    BEGIN
        SELECT @VoucherId=v.VoucherId,@LineId=v.DistributionLineId,@CartonId=ct.CartonId,
               @Site=v.SiteCode,@Part=v.PartNo,@LotNo=ml.LotNo,@MaterialLotId=v.MaterialLotId,
               @SourceSlotId=d.SourceSlotId,@ResolvedTargetSlotId=COALESCE(@TargetSlotId,v.DestinationSlotId),
               @LineQty=l.Qty,@LineReceived=l.ReceivedQty,
               @CartonQty=ct.PlannedQty,@CartonReceived=ct.ReceivedQty,
               @HuStatus=h.HandlingUnitStatus,@PalletQr=p.QrPayload
        FROM MES.FVN_ProductionOutputPalletVoucher v WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
          ON l.DistributionLineId=v.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
          ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=v.MaterialLotId
        JOIN MES.FVN_ProductionOutputPallet p WITH(UPDLOCK,HOLDLOCK) ON p.VoucherId=v.VoucherId
        JOIN MES.FVN_ProductionOutputCarton ct WITH(UPDLOCK,HOLDLOCK) ON ct.PalletId=p.PalletId
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
        WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
          AND p.QrPayload=@VoucherOrPalletQr AND h.QrPayload=@CartonQr;
    END;

    IF @VoucherId IS NULL OR @Site<>@SiteCode OR @HuStatus<>'SEALED'
        THROW 58404,N'Không tìm thấy cặp QR thuộc cùng phiếu/Pallet hoặc thùng chưa SEALED.',1;
    IF @ReceiveQty>@CartonQty-@CartonReceived OR @ReceiveQty>@LineQty-@LineReceived
        THROW 58405,N'Số lượng nhận vượt số lượng còn lại của thùng hoặc dòng phân chia.',1;
    IF @LotNo IS NULL OR @SourceSlotId IS NULL OR @ResolvedTargetSlotId IS NULL
        THROW 58406,N'Thiếu LOT hoặc Slot nguồn/đích cho MOVE.',1;
    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@SourceSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='WIP')
        THROW 58413,N'Slot nguồn không còn là Slot WIP hợp lệ.',1;
    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.FVN_Slot targetSlot
        JOIN dbo.FVN_Rack targetRack ON targetRack.SiteCode=targetSlot.SiteCode AND targetRack.RackId=targetSlot.RackId AND targetRack.IsActive=1
        JOIN dbo.FVN_Warehouse targetWh ON targetWh.SiteCode=targetRack.SiteCode AND targetWh.WarehouseId=targetRack.WarehouseId AND targetWh.IsActive=1 AND targetWh.AreaCode='FG'
        JOIN dbo.FVN_InventoryAreaSlot targetArea ON targetArea.SiteCode=targetSlot.SiteCode AND targetArea.SlotId=targetSlot.SlotId AND targetArea.IsActive=1 AND targetArea.AreaCode='FG'
        JOIN dbo.FVN_SlotMesLocation targetMap ON targetMap.SiteCode=targetSlot.SiteCode AND targetMap.SlotId=targetSlot.SlotId AND targetMap.IsPrimary=1 AND targetMap.IsActive=1
        JOIN MES.FVN_IfsInventoryLocation targetLoc ON targetLoc.SiteCode=targetMap.SiteCode AND targetLoc.LocationNo=targetMap.LocationNo AND targetLoc.IsActive=1
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=@VoucherId
        JOIN dbo.FVN_Slot sourceSlot ON sourceSlot.SiteCode=v.SiteCode AND sourceSlot.SlotId=v.DestinationSlotId
        JOIN dbo.FVN_SlotMesLocation sourceMap ON sourceMap.SiteCode=sourceSlot.SiteCode AND sourceMap.SlotId=sourceSlot.SlotId AND sourceMap.IsPrimary=1 AND sourceMap.IsActive=1
        JOIN dbo.FVN_Rack sourceRack ON sourceRack.SiteCode=sourceSlot.SiteCode AND sourceRack.RackId=sourceSlot.RackId
        WHERE targetSlot.SiteCode=@SiteCode AND targetSlot.SlotId=@ResolvedTargetSlotId AND targetSlot.IsActive=1
          AND targetWh.WarehouseId=sourceRack.WarehouseId
          AND targetMap.LocationNo=sourceMap.LocationNo
    )
        THROW 58420,N'Slot nhận phải đang hoạt động, thuộc vùng FG, có Location hợp lệ và nằm trong đúng kho FG đã được sản xuất bàn giao.',1;

    INSERT MES.FVN_ProductionOutputReceipt
        (DistributionLineId,CartonId,Qty,IdempotencyKey,DestinationSlotId,ReceiptStatus,CreatedBy)
    VALUES(@LineId,@CartonId,@ReceiveQty,@IdempotencyKey,@ResolvedTargetSlotId,'PENDING',@ActorCode);
    SET @ExistingReceiptId=SCOPE_IDENTITY();

    SELECT @ExistingReceiptId AS ReceiptId,'PENDING' AS ReceiptStatus,@ReceiveQty AS Qty,
           CAST(NULL AS bigint) AS InventoryTransactionId,CAST(0 AS bit) AS AlreadyPosted,
           v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,
           @CartonQty-@CartonReceived-@ReceiveQty AS CartonRemainingQty,
           @LineQty-@LineReceived-@ReceiveQty AS LineRemainingQty,
           @Site AS SiteCode,@LotNo AS LotNo,@MaterialLotId AS MaterialLotId,
           @SourceSlotId AS SourceSlotId,@ResolvedTargetSlotId AS TargetSlotId,
           @CartonQr AS CartonQrPayload
    FROM MES.FVN_ProductionOutputPalletVoucher v WHERE v.VoucherId=@VoucherId;
END;
GO


GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptComplete
    @ReceiptId bigint,
    @InventoryTransactionId bigint,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 58418,N'ReceiptComplete phải chạy trong UnitOfWork transaction cùng MOVE.',1;
    IF @ReceiptId<=0 OR @InventoryTransactionId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 58407,N'ReceiptId, InventoryTransactionId và Actor là bắt buộc.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @LineId bigint,@CartonId bigint,@Qty decimal(19,6),@Status varchar(16),@ReceiptTargetSlotId int;
        SELECT @LineId=DistributionLineId,@CartonId=CartonId,@Qty=Qty,@Status=ReceiptStatus,@ReceiptTargetSlotId=DestinationSlotId
        FROM MES.FVN_ProductionOutputReceipt WITH(UPDLOCK,HOLDLOCK)
        WHERE ReceiptId=@ReceiptId;
        IF @LineId IS NULL THROW 58408,N'Không tìm thấy ReceiptId.',1;
        IF @Status='POSTED'
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt
                          WHERE ReceiptId=@ReceiptId AND InventoryTransactionId=@InventoryTransactionId)
                THROW 58409,N'Receipt đã POSTED với InventoryTransactionId khác.',1;
            COMMIT TRANSACTION;
            RETURN;
        END;
        IF @Status<>'PENDING' THROW 58410,N'Receipt không ở trạng thái PENDING.',1;

        DECLARE @SiteCode nvarchar(30),@PartNo nvarchar(100),@MaterialLotId bigint,
                @SourceSlotId int,@TargetSlotId int,@FromLocationNo nvarchar(100),
                @ToLocationNo nvarchar(100);
        SELECT @SiteCode=d.SiteCode,@PartNo=d.PartNo,@MaterialLotId=d.MaterialLotId,
               @SourceSlotId=d.SourceSlotId,@TargetSlotId=COALESCE(@ReceiptTargetSlotId,v.DestinationSlotId)
        FROM MES.FVN_ProductionOutputDistributionLine l
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
        WHERE l.DistributionLineId=@LineId;
        SELECT @FromLocationNo=LocationNo FROM dbo.FVN_SlotMesLocation
        WHERE SiteCode=@SiteCode AND SlotId=@SourceSlotId AND IsPrimary=1 AND IsActive=1;
        SELECT @ToLocationNo=LocationNo FROM dbo.FVN_SlotMesLocation
        WHERE SiteCode=@SiteCode AND SlotId=@TargetSlotId AND IsPrimary=1 AND IsActive=1;

        IF NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_InventoryTransaction t
            WHERE t.InventoryTransactionId=@InventoryTransactionId
              AND t.SiteCode=@SiteCode AND t.PartNo=@PartNo AND t.MaterialLotId=@MaterialLotId
              AND t.MovementType='MOVE' AND t.Quantity=@Qty
              AND t.FromLocationNo=@FromLocationNo AND t.ToLocationNo=@ToLocationNo
              AND t.FromStockState='WIP' AND t.ToStockState='AVAILABLE'
              AND t.ReferenceType='PROD_OUT_RECEIPT'
              AND t.ReferenceNo=CONVERT(nvarchar(100),@ReceiptId)
        )
            THROW 58415,N'InventoryTransaction không khớp MOVE WIP → FG của Receipt này; không được hoàn tất nhận kho.',1;

        UPDATE MES.FVN_ProductionOutputCarton
           SET ReceivedQty=ReceivedQty+@Qty
         WHERE CartonId=@CartonId AND ReceivedQty+@Qty<=PlannedQty;
        IF @@ROWCOUNT<>1 THROW 58411,N'Số lượng thực nhận vượt số lượng carton còn lại.',1;

        UPDATE MES.FVN_ProductionOutputDistributionLine
           SET ReceivedQty=ReceivedQty+@Qty
         WHERE DistributionLineId=@LineId AND ReceivedQty+@Qty<=Qty;
        IF @@ROWCOUNT<>1 THROW 58412,N'Số lượng thực nhận vượt dòng phân chia còn lại.',1;

        UPDATE MES.FVN_ProductionOutputReceipt
           SET ReceiptStatus='POSTED',InventoryTransactionId=@InventoryTransactionId,
               PostedAtUtc=SYSUTCDATETIME(),PostedBy=@ActorCode
         WHERE ReceiptId=@ReceiptId AND ReceiptStatus='PENDING';

        COMMIT TRANSACTION;
        SELECT ReceiptId,ReceiptStatus,Qty,InventoryTransactionId,PostedAtUtc
        FROM MES.FVN_ProductionOutputReceipt WHERE ReceiptId=@ReceiptId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('334',N'Warehouse-specific FG A0 and selected rack-slot Pallet receiving');
GO
SELECT w.SiteCode,w.Name WarehouseName,r.RackName,s.SlotNumber,sm.LocationNo
FROM dbo.FVN_Warehouse w
JOIN dbo.FVN_Rack r ON r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.RackName=N'RACK_A0'
JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
WHERE w.IsActive=1 AND w.AreaCode='FG'
ORDER BY w.SiteCode,w.Name;
GO
