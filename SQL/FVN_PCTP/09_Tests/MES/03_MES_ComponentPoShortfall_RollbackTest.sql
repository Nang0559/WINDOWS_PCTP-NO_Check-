/*
 Rollback-only check of migration 220 (component PO shortfall). Everything runs inside one transaction that is ALWAYS rolled back.
 Run it ONLY on a disposable database, against a disposable RELEASED PO that has nothing received yet and at least one line:
   set @PurchaseOrderId below, run in SSMS / sqlcmd. Output: PASS lines, or an error naming the failed expectation.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59840, 'Run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '220') THROW 59841, 'Migration 220 is not applied.', 1;

DECLARE @PurchaseOrderId bigint = 0;    /* <<< disposable RELEASED PO */
DECLARE @Actor nvarchar(100) = N'TEST_220';
IF @PurchaseOrderId <= 0 THROW 59842, 'Set @PurchaseOrderId to a disposable RELEASED purchase order.', 1;

BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @LineId bigint, @OrderQty decimal(18,3), @LotId bigint, @LotQty decimal(18,3), @n int, @q decimal(18,3);
    IF (SELECT Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @PurchaseOrderId) <> 'RELEASED'
        THROW 59843, 'Test PO must be RELEASED.', 1;
    IF EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId AND ReceivedQty > 0)
        THROW 59844, 'Test PO must have nothing received.', 1;
    SELECT TOP (1) @LineId = l.PurchaseOrderLineId, @OrderQty = l.OrderQty
      FROM MES.FVN_ComponentPurchaseOrderLine l WHERE l.PurchaseOrderId = @PurchaseOrderId ORDER BY l.[LineNo];
    SELECT TOP (1) @LotId = ComponentLotId, @LotQty = IssuedQty FROM MES.FVN_ComponentLot
     WHERE PurchaseOrderLineId = @LineId AND Status = 'ISSUED' ORDER BY ComponentLotId;
    IF @LotId IS NULL THROW 59845, 'Test line has no ISSUED LOT.', 1;

    /* 1. Recall one LOT: it is CANCELLED and logged as VOID; a second recall is refused. */
    EXEC MES.usp_FVN_ComponentLot_Void @ComponentLotId = @LotId, @ActorCode = @Actor, @Reason = N'test recall';
    IF (SELECT Status FROM MES.FVN_ComponentLot WHERE ComponentLotId = @LotId) <> 'CANCELLED' THROW 59846, 'FAIL 1a: LOT not cancelled.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory WHERE ComponentLotId = @LotId AND ActionCode = 'VOID') THROW 59847, 'FAIL 1b: no VOID row.', 1;
    BEGIN TRY EXEC MES.usp_FVN_ComponentLot_Void @ComponentLotId = @LotId, @ActorCode = @Actor, @Reason = N'again'; THROW 59848, 'FAIL 1c: second recall accepted.', 1; END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59848 THROW; END CATCH;
    PRINT 'PASS 1: recall one LOT';

    /* 2. Re-issue covers exactly the recalled quantity with new LOT numbers (never reusing one). */
    DECLARE @new TABLE (ComponentLotId bigint, MaterialLotId bigint, LotNo nvarchar(120), QrPayload nvarchar(500), IssuedQty decimal(18,3),
                        [LineNo] int, PartNo nvarchar(100), PartDescription nvarchar(250), PoStatusCode int);
    INSERT @new EXEC MES.usp_FVN_ComponentPoLine_ReissueRemaining @PurchaseOrderLineId = @LineId, @ActorCode = @Actor, @Reason = N'test re-issue';
    SELECT @q = SUM(IssuedQty), @n = COUNT(*) FROM @new;
    IF @q <> @LotQty THROW 59849, 'FAIL 2a: re-issued quantity differs from the recalled quantity.', 1;
    IF EXISTS (SELECT 1 FROM @new n JOIN MES.FVN_ComponentLot c ON c.QrPayload = n.QrPayload AND c.ComponentLotId <> n.ComponentLotId) THROW 59850, 'FAIL 2b: duplicate tem QR (221: LotNo is shared by the tems of a LOT).', 1;
    IF (SELECT SUM(IssuedQty) FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @LineId AND Status <> 'CANCELLED') <> @OrderQty THROW 59851, 'FAIL 2c: active labels do not cover the order quantity.', 1;
    BEGIN TRY EXEC MES.usp_FVN_ComponentPoLine_ReissueRemaining @PurchaseOrderLineId = @LineId, @ActorCode = @Actor, @Reason = N'nothing left'; THROW 59852, 'FAIL 2d: nothing-to-issue accepted.', 1; END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59852 THROW; END CATCH;
    PRINT 'PASS 2: re-issue after recall';

    /* 3. Short close: nothing outstanding, every unreceived LOT cancelled, quantity recorded, header stays RELEASED (nothing received). */
    EXEC MES.usp_FVN_ComponentPoLine_ShortClose @PurchaseOrderLineId = @LineId, @ActorCode = @Actor, @Reason = N'test short close';
    IF (SELECT ShortClosedQty FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @LineId) <> @OrderQty THROW 59853, 'FAIL 3a: ShortClosedQty.', 1;
    IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @LineId AND Status IN ('ISSUED','PARTIALLY_RECEIVED')) THROW 59854, 'FAIL 3b: open LOT left.', 1;
    IF (SELECT Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @PurchaseOrderId) <> 'RELEASED' THROW 59855, 'FAIL 3c: header status.', 1;
    BEGIN TRY EXEC MES.usp_FVN_ComponentPoLine_ShortClose @PurchaseOrderLineId = @LineId, @ActorCode = @Actor, @Reason = N'twice'; THROW 59856, 'FAIL 3d: second short close accepted.', 1; END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59856 THROW; END CATCH;
    PRINT 'PASS 3: short close line';

    /* 4. Supplier decides to deliver after all: re-open the short close and issue labels again. */
    EXEC MES.usp_FVN_ComponentPoLine_ReissueRemaining @PurchaseOrderLineId = @LineId, @ActorCode = @Actor, @Reason = N'make-up delivery', @ReopenShortClosed = 1;
    IF (SELECT ShortClosedQty FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @LineId) <> 0 THROW 59857, 'FAIL 4a: short close not re-opened.', 1;
    IF (SELECT SUM(IssuedQty) FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @LineId AND Status <> 'CANCELLED') <> @OrderQty THROW 59858, 'FAIL 4b: active labels do not cover the order quantity.', 1;
    PRINT 'PASS 4: make-up delivery after short close';

    IF (SELECT COUNT(*) FROM MES.FVN_ComponentPoWorkflowEvent WHERE PurchaseOrderId = @PurchaseOrderId AND ActionName IN ('LOT_VOID','LINE_REISSUE','LINE_SHORT_CLOSE')) < 5
        THROW 59859, 'FAIL 5: workflow events missing.', 1;
    PRINT 'PASS 5: workflow events';
    ROLLBACK TRANSACTION;
    PRINT 'All checks passed; transaction rolled back.';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
