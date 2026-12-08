/* Rollback 220: restore the 043 Transition and 062 Receipt_Post bodies and drop the shortfall procedures.
   Refuses to run while shortfall data exists (short-closed quantity, recalled labels) because the old objects cannot represent it. */
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59833, 'Rollback 220 may run only in FVN_PCTP.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE ShortClosedQty > 0)
    THROW 59834, 'Rollback 220 refused: lines with ShortClosedQty > 0 exist.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory WHERE ActionCode = 'VOID')
    THROW 59835, 'Rollback 220 refused: VOID label history rows exist.', 1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_Transition
        @PurchaseOrderId bigint,
        @FromStatus int,
        @ToStatus int,
        @ActorCode nvarchar(100),
        @Reason nvarchar(500)=NULL,
        @CorrelationId uniqueidentifier=NULL
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 54330,'PurchaseOrderId is required.',1;
        IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 54331,'ActorCode is required.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.FVN_sys_WorkflowTransitions
            WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1)
            THROW 54332,'Transition is not configured in the shared workflow table.',1;
        IF @ToStatus IN(30,40)
            THROW 54333,'Receipt-driven statuses are posted by component receipt and cannot be set manually.',1;
        IF @ToStatus=900 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
            THROW 54334,'Cancel reason is required.',1;
        IF @ToStatus=50 AND @FromStatus=30 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
            THROW 54335,'Short-close reason is required.',1;

        DECLARE @Status varchar(20),@Action nvarchar(80),@Lots int=0,@Note nvarchar(500);
        SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
        BEGIN TRY
            BEGIN TRANSACTION;
            SELECT @Status=Status FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
            WHERE PurchaseOrderId=@PurchaseOrderId;
            IF @Status IS NULL THROW 54336,'Component purchase order was not found.',1;
            IF MES.fn_FVN_ComponentPoStatusCode(@Status)<>@FromStatus
                THROW 54337,'Order state has changed; reload and retry.',1;
            SELECT TOP (1) @Action=ActionName FROM dbo.FVN_sys_WorkflowTransitions
            WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1
            ORDER BY Id;

            IF @ToStatus=10
            BEGIN
                IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId=@PurchaseOrderId)
                    THROW 54338,'Cannot validate an order without lines.',1;
                IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine l
                          WHERE l.PurchaseOrderId=@PurchaseOrderId AND NOT EXISTS(
                            SELECT 1 FROM IFS.FVN_InventoryPart p WHERE p.SiteCode=l.SiteCode AND p.PartNo=l.PartNo))
                    THROW 54339,'A PartNo of the order no longer exists in the IFS part master.',1;
                IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder h
                          JOIN MES.FVN_SupplierIdentity s ON s.SupplierCode=h.SupplierCode
                          WHERE h.PurchaseOrderId=@PurchaseOrderId)
                    THROW 54340,'Supplier identity of the order does not exist.',1;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='VALIDATED',
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=20
            BEGIN
                /* Existing release procedure issues the LOT/QR labels and sets Status=RELEASED. */
                EXEC MES.usp_FVN_ComponentPO_Release @PurchaseOrderId=@PurchaseOrderId,@ReleasedBy=@ActorCode;
                SELECT @Lots=COUNT(*) FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=50
            BEGIN
                /* Lots never received are cancelled; partially received lots are closed at the received quantity. */
                UPDATE c SET Status='CANCELLED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0 AND c.Status='ISSUED';
                UPDATE c SET Status='RECEIVED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.Status='PARTIALLY_RECEIVED';
                SET @Note=CASE WHEN @Reason IS NULL THEN NULL ELSE N'[CLOSE] '+@Reason END;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CLOSED',
                       Remarks=LEFT(CONCAT(Remarks+N' | ',@Note),500),
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=900
            BEGIN
                IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine
                          WHERE PurchaseOrderId=@PurchaseOrderId AND ReceivedQty>0)
                    THROW 54341,'An order that already received quantity cannot be cancelled; use short close.',1;
                UPDATE c SET Status='CANCELLED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CANCELLED',
                       CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,
                       Remarks=LEFT(CONCAT(Remarks+N' | ',N'[CANCEL] '+@Reason),500),
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE THROW 54342,'Unsupported component PO target status.',1;

            INSERT MES.FVN_ComponentPoWorkflowEvent(PurchaseOrderId,ProcessCode,FromStatus,ToStatus,ActionName,
                Reason,ActorCode,CorrelationId)
            VALUES(@PurchaseOrderId,'MES_COMPONENT_PO',@FromStatus,@ToStatus,@Action,@Reason,@ActorCode,@CorrelationId);
            COMMIT TRANSACTION;

            SELECT @PurchaseOrderId AS PurchaseOrderId,@FromStatus AS FromStatus,@ToStatus AS ToStatus,
                   'MES_COMPONENT_PO' AS ProcessCode,@Lots AS LotsIssued;
        END TRY
        BEGIN CATCH
            IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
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
  UPDATE h SET Status=CASE
     WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
       WHERE x.PurchaseOrderId=h.PurchaseOrderId AND x.ReceivedQty<x.OrderQty) THEN 'RECEIVED'
     WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
       WHERE x.PurchaseOrderId=h.PurchaseOrderId AND x.ReceivedQty>0) THEN 'PARTIALLY_RECEIVED'
     ELSE h.Status END,
     UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ReceivedBy
   FROM MES.FVN_ComponentPurchaseOrder h WHERE h.PurchaseOrderId=@POId;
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
ALTER VIEW MES.vw_FVN_UiComponentPoLine
AS
SELECT l.PurchaseOrderId, l.SiteCode, l.[LineNo] AS [LineNo], l.PartNo, l.PartDescription, l.OrderQty, l.ReceivedQty,
       l.OrderQty - l.ReceivedQty AS DiffQty, l.UnitCode, l.NeedByDate
FROM MES.FVN_ComponentPurchaseOrderLine l;
GO
DROP PROCEDURE MES.usp_FVN_ComponentPoLine_ReissueRemaining;
DROP PROCEDURE MES.usp_FVN_ComponentLot_Void;
DROP PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose;
DROP PROCEDURE MES.usp_FVN_ComponentPo_RefreshStatus;
GO
ALTER TABLE MES.FVN_ComponentLotLabelHistory DROP CONSTRAINT CK_MES_FVN_ComponentLotLabelHistory_Action;
ALTER TABLE MES.FVN_ComponentLotLabelHistory ADD CONSTRAINT CK_MES_FVN_ComponentLotLabelHistory_Action CHECK (ActionCode IN ('INITIAL_PRINT', 'REPRINT'));
ALTER TABLE MES.FVN_ComponentPurchaseOrderLine DROP CONSTRAINT CK_MES_FVN_ComponentPOL_Short;
ALTER TABLE MES.FVN_ComponentPurchaseOrderLine DROP CONSTRAINT DF_MES_FVN_ComponentPOL_ShortClosed;
ALTER TABLE MES.FVN_ComponentPurchaseOrderLine DROP COLUMN ShortClosedQty, ShortCloseReason, ShortClosedBy, ShortClosedAtUtc;
ALTER TABLE MES.FVN_ComponentLot DROP COLUMN OriginalIssuedQty;
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '220';
GO
