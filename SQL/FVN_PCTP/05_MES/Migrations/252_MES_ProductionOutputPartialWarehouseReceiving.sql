/*
 Migration 252: partial receipt of production output cartons.
 Claim, StockMovementService MOVE (WIP -> FG), and receipt completion must share one UnitOfWork transaction.
 No direct writes to InventoryBalance / InventoryTransaction or IFS mirror tables.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER. Rollback: Rollback/252_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58400,N'Migration 252 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251')
    THROW 58401,N'Cần chạy migration 251 trước migration 252.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
    THROW 58402,N'Thiếu package hoặc canonical stock movement nền.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'ReceivedQty') IS NULL
        ALTER TABLE MES.FVN_ProductionOutputCarton ADD ReceivedQty decimal(19,6) NOT NULL
            CONSTRAINT DF_FVN_OutputCarton_Received DEFAULT(0) WITH VALUES;

    IF COL_LENGTH(N'MES.FVN_ProductionOutputReceipt',N'PostedBy') IS NULL
        ALTER TABLE MES.FVN_ProductionOutputReceipt ADD PostedBy nvarchar(100) NULL;

    IF NOT EXISTS(SELECT 1 FROM sys.check_constraints
                  WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton')
                    AND name=N'CK_FVN_OutputCarton_Received')
        ALTER TABLE MES.FVN_ProductionOutputCarton WITH CHECK
            ADD CONSTRAINT CK_FVN_OutputCarton_Received CHECK(ReceivedQty>=0 AND ReceivedQty<=PlannedQty);

    IF OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputReceipt
        (
            ReceiptId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ProductionOutputReceipt PRIMARY KEY,
            DistributionLineId bigint NOT NULL,
            CartonId bigint NOT NULL,
            Qty decimal(19,6) NOT NULL,
            IdempotencyKey nvarchar(180) NOT NULL,
            InventoryTransactionId bigint NULL,
            ReceiptStatus varchar(16) NOT NULL CONSTRAINT DF_FVN_OutputReceipt_Status DEFAULT('PENDING'),
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputReceipt_Created DEFAULT SYSUTCDATETIME(),
            CreatedBy nvarchar(100) NOT NULL,
            PostedAtUtc datetime2(3) NULL,
            PostedBy nvarchar(100) NULL,
            CONSTRAINT FK_FVN_OutputReceipt_Line FOREIGN KEY(DistributionLineId)
                REFERENCES MES.FVN_ProductionOutputDistributionLine(DistributionLineId),
            CONSTRAINT FK_FVN_OutputReceipt_Carton FOREIGN KEY(CartonId)
                REFERENCES MES.FVN_ProductionOutputCarton(CartonId),
            CONSTRAINT UQ_FVN_OutputReceipt_Idempotency UNIQUE(IdempotencyKey),
            CONSTRAINT CK_FVN_OutputReceipt_Qty CHECK(Qty>0),
            CONSTRAINT CK_FVN_OutputReceipt_Status CHECK(ReceiptStatus IN('PENDING','POSTED','CANCELLED'))
        );
        CREATE INDEX IX_FVN_OutputReceipt_CartonStatus
            ON MES.FVN_ProductionOutputReceipt(CartonId,ReceiptStatus)
            INCLUDE(Qty,InventoryTransactionId);
    END;

    IF EXISTS(SELECT 1 FROM sys.key_constraints
              WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputReceipt')
                AND name=N'UQ_FVN_OutputReceipt_InventoryTxn')
        ALTER TABLE MES.FVN_ProductionOutputReceipt DROP CONSTRAINT UQ_FVN_OutputReceipt_InventoryTxn;
    IF NOT EXISTS(SELECT 1 FROM sys.indexes
                  WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputReceipt')
                    AND name=N'UX_FVN_OutputReceipt_InventoryTxn')
        CREATE UNIQUE INDEX UX_FVN_OutputReceipt_InventoryTxn
            ON MES.FVN_ProductionOutputReceipt(InventoryTransactionId)
            WHERE InventoryTransactionId IS NOT NULL;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaim',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaim AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaim
    @SiteCode nvarchar(30),
    @VoucherOrPalletQr nvarchar(120),
    @CartonQr nvarchar(120),
    @ReceiveQty decimal(19,6),
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(180)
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

    DECLARE @ExistingReceiptId bigint;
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
        )
            THROW 58416,N'IdempotencyKey đã được dùng cho một QR hoặc số lượng khác.',1;

        SELECT r.ReceiptId,r.ReceiptStatus,r.Qty,r.InventoryTransactionId,
               CAST(CASE WHEN r.ReceiptStatus='POSTED' THEN 1 ELSE 0 END AS bit) AS AlreadyPosted,
               v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,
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
            @SourceSlotId int,@TargetSlotId int,@LineQty decimal(19,6),
            @LineReceived decimal(19,6),@CartonQty decimal(19,6),@CartonReceived decimal(19,6),
            @HuStatus varchar(16),@PalletQr nvarchar(120);

    SELECT @VoucherId=v.VoucherId,@LineId=v.DistributionLineId,@CartonId=ct.CartonId,
           @Site=v.SiteCode,@Part=v.PartNo,@LotNo=ml.LotNo,@MaterialLotId=v.MaterialLotId,
           @SourceSlotId=d.SourceSlotId,@TargetSlotId=v.DestinationSlotId,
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
               @SourceSlotId=d.SourceSlotId,@TargetSlotId=v.DestinationSlotId,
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
    IF @LotNo IS NULL OR @SourceSlotId IS NULL OR @TargetSlotId IS NULL
        THROW 58406,N'Thiếu LOT hoặc Slot nguồn/đích cho MOVE.',1;
    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@SourceSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='WIP')
        THROW 58413,N'Slot nguồn không còn là Slot WIP hợp lệ.',1;
    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@TargetSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG')
        THROW 58414,N'Slot đích không còn là Slot FG hợp lệ.',1;

    INSERT MES.FVN_ProductionOutputReceipt
        (DistributionLineId,CartonId,Qty,IdempotencyKey,ReceiptStatus,CreatedBy)
    VALUES(@LineId,@CartonId,@ReceiveQty,@IdempotencyKey,'PENDING',@ActorCode);
    SET @ExistingReceiptId=SCOPE_IDENTITY();

    SELECT @ExistingReceiptId AS ReceiptId,'PENDING' AS ReceiptStatus,@ReceiveQty AS Qty,
           CAST(NULL AS bigint) AS InventoryTransactionId,CAST(0 AS bit) AS AlreadyPosted,
           v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,
           @CartonQty-@CartonReceived-@ReceiveQty AS CartonRemainingQty,
           @LineQty-@LineReceived-@ReceiveQty AS LineRemainingQty,
           @Site AS SiteCode,@LotNo AS LotNo,@MaterialLotId AS MaterialLotId,
           @SourceSlotId AS SourceSlotId,@TargetSlotId AS TargetSlotId,
           @CartonQr AS CartonQrPayload
    FROM MES.FVN_ProductionOutputPalletVoucher v WHERE v.VoucherId=@VoucherId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptComplete',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptComplete AS BEGIN SET NOCOUNT ON; END;');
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
        DECLARE @LineId bigint,@CartonId bigint,@Qty decimal(19,6),@Status varchar(16);
        SELECT @LineId=DistributionLineId,@CartonId=CartonId,@Qty=Qty,@Status=ReceiptStatus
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
               @SourceSlotId=d.SourceSlotId,@TargetSlotId=v.DestinationSlotId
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

IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputReceiptStatus',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputReceiptStatus;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputReceiptStatus
AS
SELECT v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.SiteCode,v.PartNo,v.CustomerNo,
       v.DestinationSlotId,sm.LocationNo AS DestinationLocation,
       l.DistributionLineId,l.Qty AS AllocatedQty,l.ReceivedQty AS LineReceivedQty,
       ct.CartonId,ct.PlannedQty AS CartonQty,ct.ReceivedQty AS CartonReceivedQty,
       h.ContainerCode,h.QrPayload AS CartonQrPayload,
       CAST(ct.PlannedQty-ct.ReceivedQty AS decimal(19,6)) AS CartonRemainingQty
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='252')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('252',N'Partial production output warehouse receiving with atomic WIP to FG MOVE');
GO
