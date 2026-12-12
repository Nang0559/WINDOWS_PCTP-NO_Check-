/*
 CORQ ledger smoke test (migrations 264-274): issue -> partial receive -> replay -> return, on ONE real PART lot,
 inside a single transaction that is ALWAYS rolled back. Nothing is kept (IDENTITY / sequence values are burnt).

 What it answers (these were open after the migrations were applied, because the CORQ tables were empty):
   1. Issue posts PART(AVAILABLE) -> PART(BLOCKED) at the same Location and leaves FVN_SlotLot unchanged.
   2. Partial receive posts PART(BLOCKED) -> FG(AVAILABLE) and projects PART slot -qty / FG slot +qty into dbo.FVN_SlotLot
      (migration 270). If the PART slot has no FVN_SlotLot row for the LOT, MES.usp_FVN_CustomerOrderPart_MoveSlotProjection
      skips the PART side silently: this script reports that as WARN (ledger moved, projection did not).
   3. Replaying the same IdempotencyKey changes nothing.
   4. Return of the in-transit remainder posts PART(BLOCKED) -> PART(AVAILABLE) and reopens the request (PARTIAL).
   5. The reconciliation view (269/274) shows FgDifferenceQty = 0.
   6. Receiving more than is left is refused (error 62814). This step is LAST: the procedures roll back the whole outer
      transaction on error (no savepoints), so nothing can run after it.
 It also reports, per Location, ledger total (all states) versus the sum of FVN_SlotLot (the invariant of usp_FVN_Slot_SaveLots).

 Safety
   - @Run = 0 (default): only shows which LOT / slots / customer it WOULD use. Nothing is written.
   - @Run = 1: writes inside a transaction and rolls back. It locks the balance rows of the chosen LOT until the end (seconds).
     Run it outside shifts, and not while someone is issuing / receiving / delivering the same part.
   - Quantities are whole numbers (FVN_SlotLot.Quantity is int). Needs a FIFO-first PART lot with at least 3 units available.
   - To force a site: set @SiteFilter. To run it: change "@Run bit = 0" to "@Run bit = 1" in a COPY of this file.
 Output: result sets (candidate, log, snapshots, rollback check). Not executed on SQL Server by the author.
*/
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @Run bit = 0;
DECLARE @SiteFilter nvarchar(30) = NULL;   -- e.g. N'VN2W'
DECLARE @Q int = 3;                        -- units issued (receive 2, return 1)
DECLARE @Actor nvarchar(100) = N'SMOKE_TEST';

IF DB_NAME() <> N'FVN_PCTP' THROW 64000, N'Smoke test chi chay trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Receive', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Return', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection', N'P') IS NULL
    THROW 64001, N'Thieu procedure CORQ (migration 264-270).', 1;

DECLARE @Site nvarchar(30), @Part nvarchar(100), @Lot bigint, @LotNo nvarchar(400), @PartLoc nvarchar(100),
        @PartSlot int, @FgSlot int, @FgLoc nvarchar(100), @Cust nvarchar(30), @Avail int;

;WITH c AS
(
    SELECT b.SiteCode, b.PartNo, b.MaterialLotId, b.LocationNo, la.RepresentativeSlotId AS SlotId,
           CONVERT(int, b.OnHandQty - b.ReservedQty) AS Avail, f.LotNo,
           DENSE_RANK() OVER (PARTITION BY b.SiteCode, b.PartNo ORDER BY f.FifoAtUtc, f.LotNo, b.MaterialLotId) AS FifoRank
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
         AND la.AreaCount = 1 AND la.AreaCode = 'PART'
    JOIN MES.vw_FVN_InventoryLotBalance f ON f.SiteCode = b.SiteCode AND f.PartNo = b.PartNo
         AND f.MaterialLotId = b.MaterialLotId
    WHERE b.StockState = 'AVAILABLE' AND b.OnHandQty > b.ReservedQty
)
SELECT TOP (1) @Site = c.SiteCode, @Part = c.PartNo, @Lot = c.MaterialLotId, @LotNo = c.LotNo,
       @PartLoc = c.LocationNo, @PartSlot = c.SlotId, @Avail = c.Avail
FROM c
JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = c.SiteCode AND ip.PartNo = c.PartNo
WHERE c.FifoRank = 1 AND c.SlotId IS NOT NULL AND c.Avail >= @Q
  AND (@SiteFilter IS NULL OR c.SiteCode = @SiteFilter)
  AND EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot a
              WHERE a.SiteCode = c.SiteCode AND a.SlotId = c.SlotId AND a.AreaCode = 'PART' AND a.IsActive = 1)
  AND EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot a
              JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = a.SiteCode AND m.SlotId = a.SlotId AND m.IsPrimary = 1 AND m.IsActive = 1
              WHERE a.SiteCode = c.SiteCode AND a.AreaCode = 'FG' AND a.IsActive = 1)
ORDER BY c.Avail DESC;

IF @Part IS NULL
BEGIN
    SELECT N'KHONG CO UNG VIEN: can 1 LOT FIFO-dau o khu PART, >= 3 don vi kha dung, ma co trong IFS.FVN_InventoryPart, va site co slot FG.' AS Result;
    SELECT la.AreaCode, b.SiteCode, COUNT(*) AS BalanceRows, SUM(b.OnHandQty - b.ReservedQty) AS AvailableQty
    FROM MES.FVN_InventoryBalance b
    LEFT JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
    WHERE b.StockState = 'AVAILABLE' GROUP BY la.AreaCode, b.SiteCode ORDER BY 1, 2;
    RETURN;
END;

SELECT TOP (1) @FgSlot = a.SlotId, @FgLoc = m.LocationNo
FROM dbo.FVN_InventoryAreaSlot a
JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = a.SiteCode AND m.SlotId = a.SlotId AND m.IsPrimary = 1 AND m.IsActive = 1
WHERE a.SiteCode = @Site AND a.AreaCode = 'FG' AND a.IsActive = 1
ORDER BY a.SlotId;
SELECT TOP (1) @Cust = CustomerNo FROM IFS.FVN_Customer ORDER BY CustomerNo;

SELECT @Run AS Run, @Site AS SiteCode, @Part AS PartNo, @Lot AS MaterialLotId, @LotNo AS LotNo,
       @PartLoc AS PartLocation, @PartSlot AS PartSlotId, @Avail AS PartAvailable,
       @FgLoc AS FgLocation, @FgSlot AS FgSlotId, @Cust AS CustomerNo, @Q AS IssueQty;

IF @Run = 0
BEGIN
    SELECT N'DRY: chua ghi gi. Doi "@Run bit = 0" thanh 1 trong BAN SAO cua file de chay that (van ROLLBACK cuoi cung).' AS Note;
    RETURN;
END;

DECLARE @Log TABLE (Step int NOT NULL, Seq int IDENTITY(1,1) NOT NULL, CheckName nvarchar(200) NOT NULL,
                    Expected nvarchar(60) NULL, Actual nvarchar(60) NULL, Result varchar(8) NOT NULL);
DECLARE @Snap TABLE (Step int NOT NULL, Label nvarchar(40) NOT NULL, PartAvail int, PartBlocked int, FgAvail int, FgBlocked int,
                     SlotLotPartSlot int, SlotLotFgSlot int, LedgerPartLoc int, SlotLotPartLoc int, LedgerFgLoc int, SlotLotFgLoc int);

DECLARE @PA decimal(19,6), @PB decimal(19,6), @FA decimal(19,6), @FB decimal(19,6), @SlP decimal(19,6), @SlF decimal(19,6),
        @LedP decimal(19,6), @SlotP decimal(19,6), @LedF decimal(19,6), @SlotF decimal(19,6);
DECLARE @B_PA decimal(19,6), @B_PB decimal(19,6), @B_FA decimal(19,6), @B_FB decimal(19,6), @B_SlP decimal(19,6), @B_SlF decimal(19,6),
        @B_LedP decimal(19,6), @B_SlotP decimal(19,6), @B_LedF decimal(19,6), @B_SlotF decimal(19,6);
DECLARE @TxnBefore bigint = (SELECT COUNT_BIG(*) FROM MES.FVN_InventoryTransaction);
DECLARE @ReqId bigint, @LineId bigint, @Tag nvarchar(40) = CONVERT(nvarchar(40), NEWID()), @Err nvarchar(2048), @ErrNo int;
DECLARE @Status varchar(20), @RecvStatus varchar(10), @Cnt int, @Diff decimal(19,6), @Fulfil varchar(30), @Qty2 decimal(19,6) = 2;
DECLARE @Step int = 0;
DECLARE @KIss nvarchar(160), @KRcv nvarchar(160), @KRet nvarchar(160), @KOver nvarchar(160);
SELECT @KIss = @Tag + N'|ISS', @KRcv = @Tag + N'|RCV', @KRet = @Tag + N'|RET', @KOver = @Tag + N'|OVR';

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---- Step 0: baseline ---- */
    SET @Step = 0;
    SELECT @PA = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @PB = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0),
           @FA = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @FB = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0)
    FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND PartNo = @Part AND MaterialLotId = @Lot;
    SELECT @SlP = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @PartSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @SlF = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @FgSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @LedP = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @PartLoc;
    SELECT @LedF = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @FgLoc;
    SELECT @SlotP = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @PartLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    SELECT @SlotF = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @FgLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    SELECT @B_PA = @PA, @B_PB = @PB, @B_FA = @FA, @B_FB = @FB, @B_SlP = @SlP, @B_SlF = @SlF,
           @B_LedP = @LedP, @B_SlotP = @SlotP, @B_LedF = @LedF, @B_SlotF = @SlotF;
    INSERT @Snap VALUES (0, N'baseline', @PA, @PB, @FA, @FB, @SlP, @SlF, @LedP, @SlotP, @LedF, @SlotF);
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (0, N'PART location: ledger (moi trang thai) = SUM(FVN_SlotLot) truoc khi thu',
       CONVERT(nvarchar(60), CONVERT(bigint, @LedP)), CONVERT(nvarchar(60), CONVERT(bigint, @SlotP)),
       CASE WHEN @LedP = @SlotP THEN 'PASS' ELSE 'WARN' END),
      (0, N'FG location: ledger (moi trang thai) = SUM(FVN_SlotLot) truoc khi thu',
       CONVERT(nvarchar(60), CONVERT(bigint, @LedF)), CONVERT(nvarchar(60), CONVERT(bigint, @SlotF)),
       CASE WHEN @LedF = @SlotF THEN 'PASS' ELSE 'WARN' END),
      (0, N'LOT thu co dong FVN_SlotLot o slot PART (de projection tru duoc)',
       N'>= ' + CONVERT(nvarchar(20), @Q), CONVERT(nvarchar(60), CONVERT(bigint, @SlP)),
       CASE WHEN @SlP >= @Q THEN 'PASS' ELSE 'WARN' END);

    /* ---- Step 1: request (inserted directly, not through the importer) ---- */
    SET @Step = 1;
    INSERT MES.FVN_CustomerOrderPartRequest
        (RequestNo, SiteCode, CustomerNo, SourceTableName, SourceRowId, OrderNo, PartNo, RequestedQty,
         DestinationSlotId, IdempotencyKey, CreatedBy)
    VALUES (N'SMOKE-' + LEFT(@Tag, 30), @Site, @Cust, N'SMOKETEST_ROLLBACK', 1, N'SMOKE-ORDER', @Part, @Q,
            @FgSlot, N'SMOKE|REQ|' + @Tag, @Actor);
    SET @ReqId = SCOPE_IDENTITY();
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES (1, N'Tao request thu', N'RequestId > 0', CONVERT(nvarchar(30), @ReqId), 'PASS');

    /* ---- Step 2: issue @Q ---- */
    SET @Step = 2;
    EXEC MES.usp_FVN_CustomerOrderPartRequest_Issue @RequestId = @ReqId, @MaterialLotId = @Lot, @FromSlotId = @PartSlot,
         @Quantity = @Q, @IdempotencyKey = @KIss, @ActorCode = @Actor;
    SELECT @LineId = IssueLineId FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE RequestId = @ReqId;
    /*SNAPSHOT*/
    SELECT @PA = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @PB = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0),
           @FA = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @FB = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0)
    FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND PartNo = @Part AND MaterialLotId = @Lot;
    SELECT @SlP = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @PartSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @SlF = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @FgSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @LedP = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @PartLoc;
    SELECT @LedF = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @FgLoc;
    SELECT @SlotP = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @PartLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    SELECT @SlotF = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @FgLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    INSERT @Snap VALUES (2, N'sau xuat', @PA, @PB, @FA, @FB, @SlP, @SlF, @LedP, @SlotP, @LedF, @SlotF);
    SELECT @RecvStatus = ReceiveStatus FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IssueLineId = @LineId;
    SELECT @Status = Status FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId = @ReqId;
    SELECT @Cnt = COUNT(*) FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WHERE IssueLineId = @LineId;
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (2, N'PART AVAILABLE giam dung so xuat', CONVERT(nvarchar(60), CONVERT(bigint, @B_PA - @Q)), CONVERT(nvarchar(60), CONVERT(bigint, @PA)), CASE WHEN @PA = @B_PA - @Q THEN 'PASS' ELSE 'FAIL' END),
      (2, N'PART BLOCKED tang dung so xuat (hang dang chuyen o nguon)', CONVERT(nvarchar(60), CONVERT(bigint, @B_PB + @Q)), CONVERT(nvarchar(60), CONVERT(bigint, @PB)), CASE WHEN @PB = @B_PB + @Q THEN 'PASS' ELSE 'FAIL' END),
      (2, N'FG chua co ton (AVAILABLE) tu lenh xuat', CONVERT(nvarchar(60), CONVERT(bigint, @B_FA)), CONVERT(nvarchar(60), CONVERT(bigint, @FA)), CASE WHEN @FA = @B_FA THEN 'PASS' ELSE 'FAIL' END),
      (2, N'FG chua co ton BLOCKED (khong de BLOCKED o Location FG)', CONVERT(nvarchar(60), CONVERT(bigint, @B_FB)), CONVERT(nvarchar(60), CONVERT(bigint, @FB)), CASE WHEN @FB = @B_FB THEN 'PASS' ELSE 'FAIL' END),
      (2, N'FVN_SlotLot slot PART khong doi khi xuat', CONVERT(nvarchar(60), CONVERT(bigint, @B_SlP)), CONVERT(nvarchar(60), CONVERT(bigint, @SlP)), CASE WHEN @SlP = @B_SlP THEN 'PASS' ELSE 'FAIL' END),
      (2, N'Dong xuat o trang thai PENDING', N'PENDING', ISNULL(@RecvStatus, N'(none)'), CASE WHEN @RecvStatus = 'PENDING' THEN 'PASS' ELSE 'FAIL' END),
      (2, N'Request sau khi xuat du', N'ISSUED', ISNULL(@Status, N'(none)'), CASE WHEN @Status = 'ISSUED' THEN 'PASS' ELSE 'FAIL' END),
      (2, N'Co 1 event IFS outbox (PENDING)', N'1', CONVERT(nvarchar(20), @Cnt), CASE WHEN @Cnt = 1 THEN 'PASS' ELSE 'FAIL' END);

    /* ---- Step 3: partial receive 2 ---- */
    SET @Step = 3;
    EXEC MES.usp_FVN_CustomerOrderPartIssue_Receive @IssueLineId = @LineId, @ReceivedQty = @Qty2,
         @IdempotencyKey = @KRcv, @ActorCode = @Actor, @Note = N'smoke';
    /*SNAPSHOT*/
    SELECT @PA = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @PB = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0),
           @FA = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @FB = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0)
    FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND PartNo = @Part AND MaterialLotId = @Lot;
    SELECT @SlP = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @PartSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @SlF = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @FgSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @LedP = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @PartLoc;
    SELECT @LedF = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @FgLoc;
    SELECT @SlotP = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @PartLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    SELECT @SlotF = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @FgLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    INSERT @Snap VALUES (3, N'sau nhan 2', @PA, @PB, @FA, @FB, @SlP, @SlF, @LedP, @SlotP, @LedF, @SlotF);
    SELECT @RecvStatus = ReceiveStatus FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IssueLineId = @LineId;
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (3, N'PART BLOCKED con 1 (xuat 3 - nhan 2)', CONVERT(nvarchar(60), CONVERT(bigint, @B_PB + @Q - @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @PB)), CASE WHEN @PB = @B_PB + @Q - @Qty2 THEN 'PASS' ELSE 'FAIL' END),
      (3, N'FG AVAILABLE tang 2', CONVERT(nvarchar(60), CONVERT(bigint, @B_FA + @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @FA)), CASE WHEN @FA = @B_FA + @Qty2 THEN 'PASS' ELSE 'FAIL' END),
      (3, N'FVN_SlotLot slot FG tang 2 (projection nhan hang)', CONVERT(nvarchar(60), CONVERT(bigint, @B_SlF + @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @SlF)), CASE WHEN @SlF = @B_SlF + @Qty2 THEN 'PASS' ELSE 'FAIL' END),
      (3, N'FVN_SlotLot slot PART giam 2 (projection nguon)', CONVERT(nvarchar(60), CONVERT(bigint, @B_SlP - @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @SlP)),
        CASE WHEN @SlP = @B_SlP - @Qty2 THEN 'PASS'
             WHEN @B_SlP < @Qty2 AND @SlP = @B_SlP THEN 'WARN' ELSE 'FAIL' END),
      (3, N'FG location: chenh lech ledger - SlotLot khong doi so voi luc dau',
        CONVERT(nvarchar(60), CONVERT(bigint, @B_LedF - @B_SlotF)), CONVERT(nvarchar(60), CONVERT(bigint, @LedF - @SlotF)),
        CASE WHEN (@LedF - @SlotF) = (@B_LedF - @B_SlotF) THEN 'PASS' ELSE 'FAIL' END),
      (3, N'PART location: chenh lech ledger - SlotLot khong doi so voi luc dau',
        CONVERT(nvarchar(60), CONVERT(bigint, @B_LedP - @B_SlotP)), CONVERT(nvarchar(60), CONVERT(bigint, @LedP - @SlotP)),
        CASE WHEN (@LedP - @SlotP) = (@B_LedP - @B_SlotP) THEN 'PASS'
             WHEN @B_SlP < @Qty2 THEN 'WARN' ELSE 'FAIL' END),
      (3, N'Dong xuat PARTIAL', N'PARTIAL', ISNULL(@RecvStatus, N'(none)'), CASE WHEN @RecvStatus = 'PARTIAL' THEN 'PASS' ELSE 'FAIL' END);

    /* ---- Step 4: replay the same receive key ---- */
    SET @Step = 4;
    EXEC MES.usp_FVN_CustomerOrderPartIssue_Receive @IssueLineId = @LineId, @ReceivedQty = @Qty2,
         @IdempotencyKey = @KRcv, @ActorCode = @Actor, @Note = N'smoke';
    SELECT @FA = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @PB = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0)
    FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND PartNo = @Part AND MaterialLotId = @Lot;
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (4, N'Bam lai cung IdempotencyKey: FG AVAILABLE khong tang them', CONVERT(nvarchar(60), CONVERT(bigint, @B_FA + @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @FA)), CASE WHEN @FA = @B_FA + @Qty2 THEN 'PASS' ELSE 'FAIL' END),
      (4, N'Bam lai cung IdempotencyKey: PART BLOCKED khong giam them', CONVERT(nvarchar(60), CONVERT(bigint, @B_PB + @Q - @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @PB)), CASE WHEN @PB = @B_PB + @Q - @Qty2 THEN 'PASS' ELSE 'FAIL' END);

    /* ---- Step 5: return the in-transit remainder (1) ---- */
    SET @Step = 5;
    EXEC MES.usp_FVN_CustomerOrderPartIssue_Return @IssueLineId = @LineId, @ReturnedQty = 1,
         @ReasonCode = 'SHORT', @IdempotencyKey = @KRet, @ActorCode = @Actor, @Note = N'smoke';
    /*SNAPSHOT*/
    SELECT @PA = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @PB = ISNULL(SUM(CASE WHEN LocationNo = @PartLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0),
           @FA = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'AVAILABLE' THEN OnHandQty END), 0),
           @FB = ISNULL(SUM(CASE WHEN LocationNo = @FgLoc AND StockState = 'BLOCKED' THEN OnHandQty END), 0)
    FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND PartNo = @Part AND MaterialLotId = @Lot;
    SELECT @SlP = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @PartSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @SlF = ISNULL(SUM(Quantity), 0) FROM dbo.FVN_SlotLot WHERE SiteCode = @Site AND SlotId = @FgSlot AND ItemCode = @Part AND LotNo = @LotNo;
    SELECT @LedP = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @PartLoc;
    SELECT @LedF = ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance WHERE SiteCode = @Site AND LocationNo = @FgLoc;
    SELECT @SlotP = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @PartLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    SELECT @SlotF = ISNULL(SUM(sl.Quantity), 0) FROM dbo.FVN_SlotLot sl
      JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode = sl.SiteCode AND m.SlotId = sl.SlotId AND m.LocationNo = @FgLoc AND m.IsPrimary = 1 AND m.IsActive = 1
      WHERE sl.SiteCode = @Site;
    INSERT @Snap VALUES (5, N'sau tra 1', @PA, @PB, @FA, @FB, @SlP, @SlF, @LedP, @SlotP, @LedF, @SlotF);
    SELECT @RecvStatus = ReceiveStatus FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IssueLineId = @LineId;
    SELECT @Status = Status FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId = @ReqId;
    SELECT @Cnt = COUNT(*) FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WHERE IssueLineId = @LineId;
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (5, N'PART BLOCKED ve 0 (khong con hang dang chuyen)', CONVERT(nvarchar(60), CONVERT(bigint, @B_PB)), CONVERT(nvarchar(60), CONVERT(bigint, @PB)), CASE WHEN @PB = @B_PB THEN 'PASS' ELSE 'FAIL' END),
      (5, N'PART AVAILABLE = ban dau - 2 (xuat 3, tra 1)', CONVERT(nvarchar(60), CONVERT(bigint, @B_PA - @Q + 1)), CONVERT(nvarchar(60), CONVERT(bigint, @PA)), CASE WHEN @PA = @B_PA - @Q + 1 THEN 'PASS' ELSE 'FAIL' END),
      (5, N'FG AVAILABLE van la 2 (hang da nhan khong bi dong cham)', CONVERT(nvarchar(60), CONVERT(bigint, @B_FA + @Qty2)), CONVERT(nvarchar(60), CONVERT(bigint, @FA)), CASE WHEN @FA = @B_FA + @Qty2 THEN 'PASS' ELSE 'FAIL' END),
      (5, N'Dong xuat RECEIVED (nhan 2 + tra 1 = xuat 3)', N'RECEIVED', ISNULL(@RecvStatus, N'(none)'), CASE WHEN @RecvStatus = 'RECEIVED' THEN 'PASS' ELSE 'FAIL' END),
      (5, N'Request mo lai ve PARTIAL (da xuat thuc 2 / yeu cau 3)', N'PARTIAL', ISNULL(@Status, N'(none)'), CASE WHEN @Status = 'PARTIAL' THEN 'PASS' ELSE 'FAIL' END),
      (5, N'Co 2 event IFS outbox (xuat + tra)', N'2', CONVERT(nvarchar(20), @Cnt), CASE WHEN @Cnt = 2 THEN 'PASS' ELSE 'FAIL' END);

    /* ---- Step 6: reconciliation view ---- */
    SET @Step = 6;
    SELECT @Diff = FgDifferenceQty FROM MES.vw_FVN_CustomerOrderPartRequestReconciliation WHERE RequestId = @ReqId;
    INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
      (6, N'Doi soat: FgDifferenceQty = 0 (neu FG da co ton khac cua ma nay thi co the lech - xem WARN)',
       N'0', ISNULL(CONVERT(nvarchar(60), CONVERT(bigint, @Diff)), N'(null)'),
       CASE WHEN @Diff = 0 THEN 'PASS' WHEN @B_FA <> 0 THEN 'WARN' ELSE 'FAIL' END);
    IF COL_LENGTH(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation', N'FulfilmentStatus') IS NOT NULL
    BEGIN
        /* Dynamic: the column exists only after migration 274; a plain reference would fail the whole batch if 274 is not applied. */
        EXEC sys.sp_executesql N'SELECT @f = FulfilmentStatus FROM MES.vw_FVN_CustomerOrderPartRequestReconciliation WHERE RequestId = @r',
             N'@f varchar(30) OUTPUT, @r bigint', @f = @Fulfil OUTPUT, @r = @ReqId;
        INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES
          (6, N'FulfilmentStatus (274): da nhan du phan con lai, chua giao', N'AT_FG', ISNULL(@Fulfil, N'(null)'), CASE WHEN @Fulfil = 'AT_FG' THEN 'PASS' ELSE 'WARN' END);
    END;

    /* ---- Step 7 (LAST): over-receive must be refused. The procedure rolls back the whole outer transaction. ---- */
    SET @Step = 7;
    BEGIN TRY
        EXEC MES.usp_FVN_CustomerOrderPartIssue_Receive @IssueLineId = @LineId, @ReceivedQty = 1,
             @IdempotencyKey = @KOver, @ActorCode = @Actor;
        INSERT @Log (Step, CheckName, Expected, Actual, Result) VALUES (7, N'Nhan vuot phai bi tu choi', N'loi 62814', N'khong loi', 'FAIL');
    END TRY
    BEGIN CATCH
        INSERT @Log (Step, CheckName, Expected, Actual, Result)
        VALUES (7, N'Nhan vuot phai bi tu choi', N'loi 62814', N'loi ' + CONVERT(nvarchar(20), ERROR_NUMBER()),
                CASE WHEN ERROR_NUMBER() = 62814 THEN 'PASS' ELSE 'FAIL' END);
    END CATCH;
END TRY
BEGIN CATCH
    SET @ErrNo = ERROR_NUMBER();
    SET @Err = LEFT(ISNULL(ERROR_PROCEDURE(), N'(script)') + N': ' + ERROR_MESSAGE(), 2000);
    INSERT @Log (Step, CheckName, Expected, Actual, Result)
    VALUES (@Step, N'Loi khong mong doi - cac buoc sau bi bo qua', N'khong loi', LEFT(N'loi ' + CONVERT(nvarchar(20), @ErrNo) + N' ' + @Err, 60), 'FAIL');
    SELECT @Step AS FailedStep, @ErrNo AS ErrorNumber, @Err AS ErrorMessage;
END CATCH;

IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

SELECT Step, CheckName, Expected, Actual, Result FROM @Log ORDER BY Step, Seq;
SELECT Step, Label, PartAvail, PartBlocked, FgAvail, FgBlocked, SlotLotPartSlot, SlotLotFgSlot,
       LedgerPartLoc, SlotLotPartLoc, LedgerFgLoc, SlotLotFgLoc FROM @Snap ORDER BY Step;

SELECT CASE WHEN (SELECT COUNT_BIG(*) FROM MES.FVN_InventoryTransaction) = @TxnBefore
              AND NOT EXISTS (SELECT 1 FROM MES.FVN_CustomerOrderPartRequest WHERE SourceTableName = N'SMOKETEST_ROLLBACK')
            THEN N'ROLLBACK SACH: khong con giao dich so cai / request thu nao.'
            ELSE N'CANH BAO: con du lieu thu - kiem tra ngay!' END AS RollbackCheck,
       (SELECT COUNT(*) FROM @Log WHERE Result = 'FAIL') AS Fails,
       (SELECT COUNT(*) FROM @Log WHERE Result = 'WARN') AS Warns,
       (SELECT COUNT(*) FROM @Log WHERE Result = 'PASS') AS Passes;