/*
 Migration 224: every received component tem becomes a SEALED handling unit (carton) whose QR is the printed tem QR.

 Why: PO labels print FVN1|<LotNo>|<TemNo> (221), but "Xuất linh kiện sản xuất", production consumption, NG return and the warehouse voucher
      resolve cartons only (MES.FVN_HandlingUnit.QrPayload). Receiving never created a carton, so a printed tem could never be issued
      ("QR không hợp lệ. Kho phải quét mã định danh thùng FVN-HU"). Stock stays booked per MaterialLot (= LOT); the carton gives each tem its
      own PackedQty / issued / consumed balance (vw_FVN_HandlingUnitWipBalance) and a traceable history (FVN_HandlingUnitMaterialEvent).
 Changes
   - MES.usp_FVN_ComponentLot_SyncTemHandlingUnit (new): inside the receipt transaction, find-or-create the carton of the tem
       (SiteCode, QrPayload = ComponentLot.QrPayload, ContainerCode = TEM-<LotNo>-<TemNo>, type BOX, status SEALED) and add the received quantity to
       its single content row (partial receipts of one tem accumulate).
   - MES.usp_FVN_ComponentReceipt_Post (220 body): one extra EXEC of the helper before COMMIT. Nothing else changes.
 Not changed on purpose: usp_FVN_ComponentIssue_ResolveHandlingUnit / PostHandlingUnit / ProductionMaterial_ConsumeHandlingUnit match the carton by QrPayload
   and carry no FVN-HU prefix rule; only the C# guards had it (changed together with this migration).
 Tems received BEFORE 224 have no carton: use Diagnostics/ComponentTemHandlingUnitBackfill.sql (opt-in, review first).
 SQL Server 2016 compatible. Apply after 223. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59880, 'Migration 224 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '223')
    THROW 59881, 'Migration 223 must be registered before 224.', 1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitContent', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLot', N'U') IS NULL OR COL_LENGTH(N'MES.FVN_ComponentLot', N'TemNo') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post', N'P') IS NULL
    THROW 59882, 'HandlingUnit tables (155), ComponentLot.TemNo (221) or usp_FVN_ComponentReceipt_Post are missing.', 1;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,
    @Quantity       decimal(19,6),          /* quantity received NOW for this tem */
    @Actor          nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT = 0 THROW 59883, 'usp_FVN_ComponentLot_SyncTemHandlingUnit must run inside the receipt transaction.', 1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@Actor)), N'') IS NULL
        THROW 59884, 'ComponentLot, positive quantity and actor are required.', 1;

    DECLARE @Site nvarchar(30), @Part nvarchar(100), @LotNo nvarchar(120), @TemNo int, @Qr nvarchar(500), @MaterialLotId bigint, @InternalLot nvarchar(120);
    SELECT @Site = c.SiteCode, @Part = c.PartNo, @LotNo = c.LotNo, @TemNo = c.TemNo, @Qr = c.QrPayload, @MaterialLotId = c.MaterialLotId, @InternalLot = ml.LotNo
      FROM MES.FVN_ComponentLot c
      LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = c.MaterialLotId
     WHERE c.ComponentLotId = @ComponentLotId;
    IF @Site IS NULL THROW 59885, 'Component tem was not found.', 1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL THROW 59886, 'Component tem is not linked to a MaterialLot.', 1;
    IF LEN(@Qr) > 120 THROW 59887, 'Tem QR exceeds the 120 characters of a handling-unit QR.', 1;

    DECLARE @Lock int, @Resource nvarchar(255) = N'FVN_TemHandlingUnit:' + @Qr;
    EXEC @Lock = sys.sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @Lock < 0 THROW 59888, 'Cannot lock the tem carton.', 1;

    DECLARE @HuId bigint, @HuSite nvarchar(30), @HuStatus varchar(16);
    SELECT @HuId = HandlingUnitId, @HuSite = SiteCode, @HuStatus = HandlingUnitStatus
      FROM MES.FVN_HandlingUnit WITH (UPDLOCK, HOLDLOCK) WHERE QrPayload = @Qr;

    IF @HuId IS NULL
    BEGIN
        DECLARE @Code nvarchar(80) = LEFT(N'TEM-' + @LotNo + N'-' + CONVERT(nvarchar(10), @TemNo), 80);
        INSERT MES.FVN_HandlingUnit (SiteCode, ContainerCode, QrPayload, HandlingUnitType, HandlingUnitStatus, CreatedBy, SealedBy, SealedAtUtc)
        VALUES (@Site, @Code, @Qr, 'BOX', 'SEALED', @Actor, @Actor, SYSUTCDATETIME());
        SET @HuId = SCOPE_IDENTITY();
        INSERT MES.FVN_HandlingUnitContent (HandlingUnitId, MaterialLotId, PartNo, InternalLotNo, ProductionLotCode, PackedQty, AddedBy)
        VALUES (@HuId, @MaterialLotId, @Part, @InternalLot, NULL, @Quantity, @Actor);
    END
    ELSE
    BEGIN
        IF @HuSite <> @Site OR @HuStatus <> 'SEALED'
            THROW 59889, 'The carton of this tem exists but is not a SEALED carton of this Site.', 1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty = PackedQty + @Quantity, AddedBy = @Actor, AddedAtUtc = SYSUTCDATETIME()
         WHERE HandlingUnitId = @HuId AND MaterialLotId = @MaterialLotId AND PartNo = @Part;
        IF @@ROWCOUNT <> 1 THROW 59890, 'The carton of this tem holds a different part / LOT than the tem.', 1;
    END;
END;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post
 @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(500),
 @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
 @IdempotencyKey nvarchar(180),@ReceivedAtUtc datetime2(3)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL THROW 53220,'SiteCode is required.',1;
 IF NULLIF(LTRIM(RTRIM(@ReceiptNo)),N'') IS NULL THROW 53221,'ReceiptNo is required.',1;
 IF NULLIF(LTRIM(RTRIM(@QrPayload)),N'') IS NULL THROW 53222,'QR payload is required.',1;
 IF @Quantity<=0 THROW 53223,'Receive quantity must be positive.',1;
 IF @TargetSlotId IS NULL OR @TargetSlotId<=0 THROW 53224,'Target Slot is required.',1;
 IF NULLIF(LTRIM(RTRIM(@ReceivedBy)),N'') IS NULL THROW 53225,'ReceivedBy is required.',1;
 IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL THROW 53226,'IdempotencyKey is required.',1;
 SET @ReceivedAtUtc=ISNULL(@ReceivedAtUtc,SYSUTCDATETIME());
/* Replay of an already-posted request returns the original document; the same key with different content is rejected. */
IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
BEGIN
 IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
 BEGIN
  SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
  RETURN;
 END;
 THROW 53233,'This IdempotencyKey was already used by a different receiving request.',1;
END;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @ComponentLotId bigint,@MaterialLotId bigint,@PartNo nvarchar(100),
   @LotSite nvarchar(30),@IssuedQty decimal(18,3),@ReceivedQty decimal(18,3),
   @ReceiptId bigint,@ReceiptLineId bigint,@TxnId bigint,@SlotId int,@POId bigint;
  SELECT @ComponentLotId=ComponentLotId,@MaterialLotId=MaterialLotId,
   @PartNo=PartNo,@LotSite=SiteCode,@IssuedQty=IssuedQty,@ReceivedQty=ReceivedQty
  FROM MES.FVN_ComponentLot WITH(UPDLOCK,HOLDLOCK)
  WHERE QrPayload=@QrPayload AND Status IN('ISSUED','PARTIALLY_RECEIVED');
  IF @ComponentLotId IS NULL
  BEGIN
   IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
   BEGIN
    COMMIT TRANSACTION;
    SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
    RETURN;
   END;
   THROW 53227,'QR is not a valid active MES component LOT label.',1;
  END;
  IF @LotSite<>@SiteCode THROW 53228,'QR SiteCode does not match receiving site.',1;
  IF @MaterialLotId IS NULL THROW 53229,'Component LOT is not linked to canonical MES MaterialLot.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
  BEGIN
   IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
   BEGIN
    COMMIT TRANSACTION;
    SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
    RETURN;
   END;
   THROW 53233,'This IdempotencyKey was already used by a different receiving request.',1;
  END;
  IF @ReceivedQty+@Quantity>@IssuedQty
   THROW 53230,'Receive quantity exceeds the remaining issued quantity.',1;
  
  SELECT @POId=h.PurchaseOrderId
  FROM MES.FVN_ComponentPurchaseOrder h
  JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=h.PurchaseOrderId
  WHERE l.PurchaseOrderLineId=(SELECT PurchaseOrderLineId FROM MES.FVN_ComponentLot WHERE ComponentLotId=@ComponentLotId);

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@SiteCode AND SlotId=@TargetSlotId AND IsPrimary=1 AND IsActive=1)
   THROW 53232,'Target Slot has no active primary MES location mapping for this Site.',1;

  SELECT @ReceiptId=ComponentReceiptId FROM MES.FVN_ComponentReceipt WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND ReceiptNo=@ReceiptNo;
  IF @ReceiptId IS NULL
  BEGIN
   INSERT MES.FVN_ComponentReceipt(SiteCode,ReceiptNo,ReceivedAtUtc,ReceivedBy,Status)
   VALUES(@SiteCode,@ReceiptNo,@ReceivedAtUtc,@ReceivedBy,'POSTED');
   SET @ReceiptId=SCOPE_IDENTITY();
  END;

  INSERT MES.FVN_ComponentReceiptLine(ComponentReceiptId,ComponentLotId,MaterialLotId,
   SiteCode,PartNo,ReceivedQty,TargetSlotId,IdempotencyKey,QrPayload,ReceivedAtUtc)
  VALUES(@ReceiptId,@ComponentLotId,@MaterialLotId,@SiteCode,@PartNo,@Quantity,
   @TargetSlotId,@IdempotencyKey,@QrPayload,@ReceivedAtUtc);
  SET @ReceiptLineId=SCOPE_IDENTITY();

  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@MaterialLotId,
   @MovementType='RECEIPT',@Quantity=@Quantity,@ReferenceType='COMPONENT_PO_RECEIPT',
   @IdempotencyKey=@IdempotencyKey,@ActorCode=@ReceivedBy,
   @InventoryTransactionId=@TxnId OUTPUT,@ToSlotId=@TargetSlotId,
   @ToStockState='AVAILABLE',@ReferenceNo=@ReceiptNo,
   @ReferenceLineNo=@ReceiptLineId,@TransactionAtUtc=@ReceivedAtUtc;

  UPDATE MES.FVN_ComponentReceiptLine SET InventoryTransactionId=@TxnId
   WHERE ComponentReceiptLineId=@ReceiptLineId;
  UPDATE MES.FVN_ComponentLot SET ReceivedQty=ReceivedQty+@Quantity,
   Status=CASE WHEN ReceivedQty+@Quantity>=IssuedQty THEN 'RECEIVED' ELSE 'PARTIALLY_RECEIVED' END
   WHERE ComponentLotId=@ComponentLotId;
  UPDATE MES.FVN_MaterialLot SET LotStatus='AVAILABLE'
   WHERE MaterialLotId=@MaterialLotId AND LotStatus IN('BLOCKED','RECEIVED');
  UPDATE l SET ReceivedQty=l.ReceivedQty+@Quantity
   FROM MES.FVN_ComponentPurchaseOrderLine AS l
   JOIN MES.FVN_ComponentLot AS c ON c.PurchaseOrderLineId=l.PurchaseOrderLineId
   WHERE c.ComponentLotId=@ComponentLotId;
  /* 220: header status counts short-closed quantity (ReceivedQty + ShortClosedQty >= OrderQty). */
  EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId=@POId,@ActorCode=@ReceivedBy;
  /* 224: every received tem is a sealed carton whose QR is the printed tem QR (FVN1|LOT|TEM), so issue / consumption / NG return scan the tem itself. */
  EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId=@ComponentLotId,@Quantity=@Quantity,@Actor=@ReceivedBy;
  COMMIT TRANSACTION;
  SELECT @ReceiptId AS ComponentReceiptId,@ReceiptLineId AS ComponentReceiptLineId,
   @TxnId AS InventoryTransactionId,@ComponentLotId AS ComponentLotId,
   @MaterialLotId AS MaterialLotId,@Quantity AS ReceivedQty;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH;
END;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_SyncTemHandlingUnit TO MES_Operator;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('224', N'Received component tem = sealed carton (QR FVN1|LOT|TEM) for issue, consumption and NG return');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224';
GO
