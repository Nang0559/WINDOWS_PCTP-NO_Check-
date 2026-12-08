/*
 Migration 220: component PO shortfall - short close per line, re-issue labels for make-up deliveries (giao bu), label recall (thu hoi tem).

 Why: a RELEASED component PO could only be received in full, short-closed as a whole (30 -> 50) or cancelled while nothing was received.
   - the missing quantity was never recorded; one short line kept the header in PARTIALLY_RECEIVED for ever;
   - a supplier delivering a different pack size than the printed labels could not be received;
   - a printed LOT label could not be recalled on its own; over-delivery had no path.

 Adds / changes (no existing row is deleted):
   - MES.FVN_ComponentPurchaseOrderLine : ShortClosedQty (default 0), ShortCloseReason, ShortClosedBy, ShortClosedAtUtc;
                                          CK ReceivedQty + ShortClosedQty <= OrderQty.
   - MES.FVN_ComponentLot               : OriginalIssuedQty (set only when a part-received LOT is closed at the received quantity).
   - CK_MES_FVN_ComponentLotLabelHistory_Action now also allows 'VOID' (label recalled).
   - MES.usp_FVN_ComponentPo_RefreshStatus  : header status from the lines: RECEIVED when every line has ReceivedQty + ShortClosedQty >= OrderQty
                                              and something was received; PARTIALLY_RECEIVED when something was received; else RELEASED.
   - MES.usp_FVN_ComponentReceipt_Post      : 062 body, only the header-status UPDATE now calls RefreshStatus.
   - MES.usp_FVN_ComponentPO_Transition     : 043 body, only the CLOSE (50) branch now records ShortClosedQty and cuts a part-received LOT to its received quantity.
   - MES.usp_FVN_ComponentPoLine_ShortClose      : close the missing quantity of ONE line (reason required).
   - MES.usp_FVN_ComponentLot_Void               : recall ONE unreceived LOT/label (reason required).
   - MES.vw_FVN_UiComponentPoLine        : DiffQty = OrderQty - ReceivedQty - ShortClosedQty, new column ShortClosedQty (056 view otherwise unchanged).
   - MES.usp_FVN_ComponentPoLine_ReissueRemaining: issue new LOT/QR for the part of a line not covered by active LOTs
                                                   (optional new pack size, replace unreceived LOTs, re-open a short close, extra quantity).
 Every line procedure writes MES.FVN_ComponentPoWorkflowEvent (ActionName LINE_SHORT_CLOSE / LOT_VOID / LINE_REISSUE).
 SQL Server 2016 RTM compatible (stub + ALTER). Apply after 215. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59830, 'Migration 220 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '215')
    THROW 59831, 'Migration 215 must be registered before 220.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_Transition', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post', N'P') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLabelClaim', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentPackSpec', N'U') IS NULL
    THROW 59832, 'Component PO objects of migrations 043 / 061 / 062 / 215 are missing.', 1;
GO

IF COL_LENGTH(N'MES.FVN_ComponentPurchaseOrderLine', N'ShortClosedQty') IS NULL
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD ShortClosedQty decimal(18,3) NOT NULL
        CONSTRAINT DF_MES_FVN_ComponentPOL_ShortClosed DEFAULT (0);
IF COL_LENGTH(N'MES.FVN_ComponentPurchaseOrderLine', N'ShortCloseReason') IS NULL
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD ShortCloseReason nvarchar(500) NULL;
IF COL_LENGTH(N'MES.FVN_ComponentPurchaseOrderLine', N'ShortClosedBy') IS NULL
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD ShortClosedBy nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_ComponentPurchaseOrderLine', N'ShortClosedAtUtc') IS NULL
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD ShortClosedAtUtc datetime2(3) NULL;
IF COL_LENGTH(N'MES.FVN_ComponentLot', N'OriginalIssuedQty') IS NULL
    ALTER TABLE MES.FVN_ComponentLot ADD OriginalIssuedQty decimal(18,3) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_MES_FVN_ComponentPOL_Short')
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD CONSTRAINT CK_MES_FVN_ComponentPOL_Short
        CHECK (ShortClosedQty >= 0 AND ReceivedQty + ShortClosedQty <= OrderQty);
GO

IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_MES_FVN_ComponentLotLabelHistory_Action')
    ALTER TABLE MES.FVN_ComponentLotLabelHistory DROP CONSTRAINT CK_MES_FVN_ComponentLotLabelHistory_Action;
ALTER TABLE MES.FVN_ComponentLotLabelHistory ADD CONSTRAINT CK_MES_FVN_ComponentLotLabelHistory_Action
    CHECK (ActionCode IN ('INITIAL_PRINT', 'REPRINT', 'VOID'));
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPo_RefreshStatus', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPo_RefreshStatus AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPo_RefreshStatus
    @PurchaseOrderId bigint,
    @ActorCode       nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    /* Runs inside the caller's transaction (receipt / line procedures); it never touches DRAFT, VALIDATED, CLOSED or CANCELLED. */
    UPDATE h SET Status = CASE
         WHEN NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
                           WHERE x.PurchaseOrderId = h.PurchaseOrderId AND x.ReceivedQty + x.ShortClosedQty < x.OrderQty)
              AND EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
                           WHERE x.PurchaseOrderId = h.PurchaseOrderId AND x.ReceivedQty > 0) THEN 'RECEIVED'
         WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
                       WHERE x.PurchaseOrderId = h.PurchaseOrderId AND x.ReceivedQty > 0) THEN 'PARTIALLY_RECEIVED'
         ELSE 'RELEASED' END,
         UpdatedAtUtc = SYSUTCDATETIME(), UpdatedBy = @ActorCode
    FROM MES.FVN_ComponentPurchaseOrder h
    WHERE h.PurchaseOrderId = @PurchaseOrderId AND h.Status IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED');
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
                /* 220: the quantity still missing is recorded on every line as ShortClosedQty (it used to vanish silently). */
                DECLARE @CloseNote nvarchar(500)=ISNULL(@Reason,N'');
                UPDATE c SET Status='CANCELLED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0 AND c.Status='ISSUED';
                DELETE k FROM MES.FVN_ComponentLabelClaim k
                WHERE k.TargetKind='LOT' AND k.PurchaseOrderId=@PurchaseOrderId
                  AND EXISTS(SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.ComponentLotId=k.TargetId AND c.Status='CANCELLED');
                /* A part-received LOT is closed at the received quantity: IssuedQty is cut to ReceivedQty so DiffQty is 0. */
                UPDATE c SET OriginalIssuedQty=ISNULL(c.OriginalIssuedQty,c.IssuedQty),IssuedQty=c.ReceivedQty,Status='RECEIVED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.Status='PARTIALLY_RECEIVED';
                UPDATE MES.FVN_ComponentPurchaseOrderLine
                   SET ShortClosedQty=ShortClosedQty+(OrderQty-ReceivedQty-ShortClosedQty),
                       ShortCloseReason=LEFT(@CloseNote,500),ShortClosedBy=@ActorCode,ShortClosedAtUtc=SYSUTCDATETIME()
                WHERE PurchaseOrderId=@PurchaseOrderId AND OrderQty-ReceivedQty-ShortClosedQty>0;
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

IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_ShortClose', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose
    @PurchaseOrderLineId bigint,
    @ActorCode           nvarchar(100),
    @Reason              nvarchar(500),
    @CorrelationId       uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId <= 0 THROW 54370, 'PurchaseOrderLineId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54371, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54372, 'Short-close reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LineNo int, @Outstanding decimal(18,3), @StatusCode int, @Ev nvarchar(500);
        SELECT @POId = PurchaseOrderId, @LineNo = [LineNo] FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @POId IS NULL THROW 54373, 'Component PO line was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54374, 'Only a RELEASED or PARTIALLY_RECEIVED order can short-close a line.', 1;
        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SELECT @Outstanding = OrderQty - ReceivedQty - ShortClosedQty
          FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @Outstanding <= 0 THROW 54375, 'This line has no outstanding quantity to short-close.', 1;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND ReceivedQty = 0 AND Status = 'ISSUED';
        UPDATE MES.FVN_ComponentLot SET OriginalIssuedQty = ISNULL(OriginalIssuedQty, IssuedQty), IssuedQty = ReceivedQty, Status = 'RECEIVED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'PARTIALLY_RECEIVED';
        DELETE k FROM MES.FVN_ComponentLabelClaim k
         WHERE k.TargetKind = 'LOT' AND k.PurchaseOrderId = @POId
           AND EXISTS (SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.ComponentLotId = k.TargetId AND c.Status = 'CANCELLED');

        UPDATE MES.FVN_ComponentPurchaseOrderLine
           SET ShortClosedQty = ShortClosedQty + @Outstanding, ShortCloseReason = @Reason,
               ShortClosedBy = @ActorCode, ShortClosedAtUtc = SYSUTCDATETIME()
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId = @POId, @ActorCode = @ActorCode;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @POId;
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' thieu ', CONVERT(nvarchar(40), @Outstanding), N': ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, MES.fn_FVN_ComponentPoStatusCode(@Status), 'LINE_SHORT_CLOSE', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @POId AS PurchaseOrderId, @PurchaseOrderLineId AS PurchaseOrderLineId, @LineNo AS [LineNo],
               @Outstanding AS ShortClosedNow, MES.fn_FVN_ComponentPoStatusCode(@Status) AS PoStatusCode;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_Void', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_Void AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_Void
    @ComponentLotId bigint,
    @ActorCode      nvarchar(100),
    @Reason         nvarchar(300),
    @CorrelationId  uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ComponentLotId IS NULL OR @ComponentLotId <= 0 THROW 54380, 'ComponentLotId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54381, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54382, 'Recall reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LotNo nvarchar(120), @LotStatus varchar(20), @Recv decimal(18,3),
                @Qty decimal(18,3), @LineNo int, @LineId bigint, @Ev nvarchar(500), @StatusCode int;
        SELECT @LineId = c.PurchaseOrderLineId, @POId = l.PurchaseOrderId, @LineNo = l.[LineNo]
          FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
         WHERE c.ComponentLotId = @ComponentLotId;
        IF @POId IS NULL THROW 54383, 'Component LOT was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54384, 'Only a LOT of a RELEASED or PARTIALLY_RECEIVED order can be recalled.', 1;
        SELECT @LotNo = LotNo, @LotStatus = Status, @Recv = ReceivedQty, @Qty = IssuedQty
          FROM MES.FVN_ComponentLot WITH (UPDLOCK, HOLDLOCK) WHERE ComponentLotId = @ComponentLotId;
        IF @LotStatus <> 'ISSUED' OR @Recv <> 0
            THROW 54385, 'Only a LOT with nothing received can be recalled (a received LOT needs a return / receipt reversal).', 1;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED' WHERE ComponentLotId = @ComponentLotId;
        DELETE FROM MES.FVN_ComponentLabelClaim WHERE TargetKind = 'LOT' AND TargetId = @ComponentLotId;
        INSERT MES.FVN_ComponentLotLabelHistory (ComponentLotId, ActionCode, CopyCount, Reason, RequestedBy)
        VALUES (@ComponentLotId, 'VOID', 1, @Reason, @ActorCode);

        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' ', @LotNo, N' (', CONVERT(nvarchar(40), @Qty), N'): ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, @StatusCode, 'LOT_VOID', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @ComponentLotId AS ComponentLotId, @LotNo AS LotNo, @Qty AS VoidedQty, @POId AS PurchaseOrderId, @LineId AS PurchaseOrderLineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_ReissueRemaining', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoLine_ReissueRemaining AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_ReissueRemaining
    @PurchaseOrderLineId bigint,
    @ActorCode           nvarchar(100),
    @Reason              nvarchar(500),
    @PackQty             decimal(18,3) = NULL,   /* NULL = packing spec of the line */
    @ReplaceUnreceived   bit           = 0,      /* 1 = recall LOTs with nothing received first, then re-issue their quantity too */
    @ReopenShortClosed   bit           = 0,      /* 1 = make the short-closed quantity expected again */
    @ExtraQty            decimal(18,3) = 0,      /* over-delivery accepted: raises OrderQty of the line */
    @CorrelationId       uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId <= 0 THROW 54390, 'PurchaseOrderLineId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54391, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54392, 'Re-issue reason is required.', 1;
    IF @PackQty IS NOT NULL AND @PackQty <= 0 THROW 54393, 'PackQty must be positive.', 1;
    SET @ExtraQty = ISNULL(@ExtraQty, 0);
    IF @ExtraQty < 0 THROW 54394, 'ExtraQty cannot be negative.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @StatusCode int, @SiteCode nvarchar(30), @SupplierCode nvarchar(60),
                @PartNo nvarchar(100), @LineNo int, @OrderQty decimal(18,3), @Short decimal(18,3), @Covered decimal(18,3),
                @Uncovered decimal(18,3), @Count int, @K int, @LotQty decimal(18,3), @Pack decimal(18,3),
                @ItemId5 char(5), @SupplierId5 char(5), @BaseLot nvarchar(120), @LotNo nvarchar(120), @Qr nvarchar(500),
                @ComponentLotId bigint, @MaterialLotId bigint, @IssueDate date = CONVERT(date, GETDATE()), @Ev nvarchar(500),
                @NewFirstLotId bigint, @Replaced int = 0;
        SELECT @POId = PurchaseOrderId, @SiteCode = SiteCode, @PartNo = PartNo, @LineNo = [LineNo]
          FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @POId IS NULL THROW 54395, 'Component PO line was not found.', 1;
        SELECT @Status = Status, @SupplierCode = SupplierCode FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED')
            THROW 54396, 'Labels can be re-issued only for a RELEASED, PARTIALLY_RECEIVED or RECEIVED order.', 1;
        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SELECT @OrderQty = OrderQty, @Short = ShortClosedQty
          FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        IF @ReplaceUnreceived = 1
        BEGIN
            INSERT MES.FVN_ComponentLotLabelHistory (ComponentLotId, ActionCode, CopyCount, Reason, RequestedBy)
            SELECT ComponentLotId, 'VOID', 1, LEFT(N'Re-issue: ' + @Reason, 300), @ActorCode
              FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'ISSUED' AND ReceivedQty = 0;
            SET @Replaced = @@ROWCOUNT;
            UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED'
             WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'ISSUED' AND ReceivedQty = 0;
            DELETE k FROM MES.FVN_ComponentLabelClaim k
             WHERE k.TargetKind = 'LOT' AND k.PurchaseOrderId = @POId
               AND EXISTS (SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.ComponentLotId = k.TargetId AND c.Status = 'CANCELLED');
        END;
        IF @ReopenShortClosed = 1 SET @Short = 0;
        IF @ExtraQty > 0 SET @OrderQty = @OrderQty + @ExtraQty;
        UPDATE MES.FVN_ComponentPurchaseOrderLine
           SET OrderQty = @OrderQty, ShortClosedQty = @Short,
               ShortCloseReason = CASE WHEN @Short = 0 THEN NULL ELSE ShortCloseReason END,
               ShortClosedBy    = CASE WHEN @Short = 0 THEN NULL ELSE ShortClosedBy END,
               ShortClosedAtUtc = CASE WHEN @Short = 0 THEN NULL ELSE ShortClosedAtUtc END
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        SELECT @Covered = ISNULL(SUM(IssuedQty), 0) FROM MES.FVN_ComponentLot
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status <> 'CANCELLED';
        SET @Uncovered = @OrderQty - @Short - @Covered;
        IF @Uncovered <= 0 THROW 54397, 'Every remaining quantity of this line is already covered by active LOT labels.', 1;

        SET @Pack = @PackQty;
        IF @Pack IS NULL
            SELECT TOP (1) @Pack = s.PackQty FROM MES.FVN_ComponentPackSpec s
             WHERE s.SiteCode = @SiteCode AND s.PartNo = @PartNo AND s.IsActive = 1 AND s.SupplierCode IN (@SupplierCode, N'')
             ORDER BY CASE WHEN s.SupplierCode = N'' THEN 1 ELSE 0 END;
        IF @Pack IS NULL OR @Pack <= 0 THROW 54398, 'No packing spec for this part: declare it or pass PackQty.', 1;
        SET @Count = CONVERT(int, CEILING(@Uncovered / @Pack));
        IF @Count > 5000 THROW 54399, 'PackQty is too small: more than 5000 labels for one line.', 1;

        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode = @SupplierCode, @SupplierId5 = @SupplierId5 OUTPUT;
        EXEC MES.usp_FVN_AllocateItemId5 @SiteCode = @SiteCode, @PartNo = @PartNo, @ItemId5 = @ItemId5 OUTPUT;
        SET @BaseLot = CONVERT(char(6), @IssueDate, 12) + @SupplierId5 + @ItemId5
                     + CONVERT(varchar(20), @POId) + N'-' + CONVERT(varchar(20), @PurchaseOrderLineId);
        /* The label number (Stt, migration 214) counts EVERY LOT of the line, cancelled included: continue after the last one. */
        SELECT @K = COUNT(*) + 1 FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        DECLARE @Made int = 0;
        WHILE @Made < @Count
        BEGIN
            SET @LotNo = @BaseLot + N'-' + CONVERT(nvarchar(10), @K);
            IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE LotNo = @LotNo) BEGIN SET @K += 1; CONTINUE; END;
            IF LEN(@LotNo) > 120 THROW 54400, 'Generated component LOT exceeds 120 characters.', 1;
            SET @LotQty = CASE WHEN @Made < @Count - 1 THEN @Pack ELSE @Uncovered - @Pack * (@Count - 1) END;
            SET @Qr = N'FVN1|' + @LotNo;
            INSERT MES.FVN_ComponentLot (PurchaseOrderLineId, SiteCode, PartNo, SupplierCode, LotNo, LotIssueDate, IssuedQty, QrPayload)
            VALUES (@PurchaseOrderLineId, @SiteCode, @PartNo, @SupplierCode, @LotNo, @IssueDate, @LotQty, @Qr);
            SET @ComponentLotId = SCOPE_IDENTITY();
            IF @NewFirstLotId IS NULL SET @NewFirstLotId = @ComponentLotId;
            INSERT MES.FVN_MaterialLot (SiteCode, PartNo, LotNo, LotType, SupplierLotNo, SupplierCode, LotStatus, SourceSystem, SourceReference)
            VALUES (@SiteCode, @PartNo, @LotNo, 'RAW', @LotNo, @SupplierCode, 'BLOCKED', 'MES', N'COMPONENT_PO:' + CONVERT(nvarchar(30), @ComponentLotId));
            SET @MaterialLotId = SCOPE_IDENTITY();
            UPDATE MES.FVN_ComponentLot SET MaterialLotId = @MaterialLotId WHERE ComponentLotId = @ComponentLotId;
            SET @K += 1; SET @Made += 1;
        END;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId = @POId, @ActorCode = @ActorCode;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @POId;
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' cap them ', CONVERT(nvarchar(40), @Uncovered), N' (', @Count, N' tem x ',
                   CONVERT(nvarchar(40), @Pack), N'; thu hoi ', @Replaced, N' tem chua nhan; mo lai thieu=', @ReopenShortClosed,
                   N'; them=', CONVERT(nvarchar(40), @ExtraQty), N'): ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, MES.fn_FVN_ComponentPoStatusCode(@Status), 'LINE_REISSUE', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT c.ComponentLotId, c.MaterialLotId, c.LotNo, c.QrPayload, c.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription,
               MES.fn_FVN_ComponentPoStatusCode(@Status) AS PoStatusCode
          FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = c.PurchaseOrderLineId
         WHERE c.PurchaseOrderLineId = @PurchaseOrderLineId AND c.ComponentLotId >= @NewFirstLotId
         ORDER BY c.ComponentLotId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_UiComponentPoLine', N'V') IS NOT NULL
    EXEC(N'ALTER VIEW MES.vw_FVN_UiComponentPoLine
AS
SELECT l.PurchaseOrderId, l.SiteCode, l.[LineNo] AS [LineNo], l.PartNo, l.PartDescription, l.OrderQty, l.ReceivedQty,
       l.OrderQty - l.ReceivedQty - l.ShortClosedQty AS DiffQty, l.UnitCode, l.NeedByDate, l.ShortClosedQty
FROM MES.FVN_ComponentPurchaseOrderLine l;');
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPo_RefreshStatus       TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPoLine_ShortClose      TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_Void               TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPoLine_ReissueRemaining TO MES_Operator;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '220')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('220', N'Component PO shortfall: line short close, label re-issue for make-up delivery, LOT recall');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '220';
GO
