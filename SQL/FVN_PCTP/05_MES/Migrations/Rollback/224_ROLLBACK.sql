/* Rollback 224: restore the 220 body of MES.usp_FVN_ComponentReceipt_Post (no carton sync), drop the helper, unregister 224.
   Cartons already created for received tems are kept (they are valid SEALED cartons and hold history once issued). */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59891, 'Rollback 224 may run only in FVN_PCTP.', 1;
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
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224';
GO
