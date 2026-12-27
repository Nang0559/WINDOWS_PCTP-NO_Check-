using System;
using System.Collections.Generic;
using System.Data;
using System.IO;
using System.Linq;
using PCTP.Modules.CustomerOrderPart;
using PCTP.Modules.CustomerOrderPart.Ifs;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class CustomerOrderPartIssueScanValidatorTests
{
    private const string Part = "22105-K1N-V000";

    private static DataTable Lot(string part = Part, string area = "PART", string state = "AVAILABLE", decimal available = 100m, bool slot = true)
    {
        var t = new DataTable();
        t.Columns.Add("PartNo", typeof(string)); t.Columns.Add("AreaCode", typeof(string)); t.Columns.Add("StockState", typeof(string));
        t.Columns.Add("AvailableQty", typeof(decimal)); t.Columns.Add("SlotId", typeof(int)); t.Columns.Add("MaterialLotId", typeof(long));
        t.Rows.Add(part, area, state, available, slot ? (object)7 : DBNull.Value, 55L);
        return t;
    }

    private static CorqScanResult Run(string raw, DataTable lot, decimal remaining = 60m, decimal queued = 0m, Func<string, int> seq = null) =>
        CustomerOrderPartIssueScanValidator.Evaluate(raw, Part, remaining, _ => lot, seq ?? (_ => 0), queued);

    private static DataTable HuLots(params (long Id, string Lot, decimal Qty, decimal Available, int Slot)[] lots)
    {
        var t = new DataTable();
        t.Columns.Add("HandlingUnitId", typeof(long)); t.Columns.Add("QrPayload", typeof(string)); t.Columns.Add("LabelId", typeof(string));
        t.Columns.Add("MaterialLotId", typeof(long)); t.Columns.Add("LotNo", typeof(string)); t.Columns.Add("PartNo", typeof(string));
        t.Columns.Add("ContentQty", typeof(decimal)); t.Columns.Add("AreaCode", typeof(string)); t.Columns.Add("StockState", typeof(string));
        t.Columns.Add("AvailableQty", typeof(decimal)); t.Columns.Add("SlotId", typeof(int));
        foreach (var lot in lots)
            t.Rows.Add(90L, "FVN3R|01JQ8X7K2M9ABCDEF012345678", "01JQ8X7K2M9ABCDEF012345678",
                lot.Id, lot.Lot, Part, lot.Qty, "PART", "AVAILABLE", lot.Available, lot.Slot);
        return t;
    }

    private sealed class FixedLabelIdAllocator : ILabelIdAllocator
    {
        public string Allocate(string siteCode, string labelCategory, string labelType, string idempotencyKey, string actorCode) =>
            "01JQ8X7K2M9ABCDEF012345678";
    }

    private static string ComponentQr(params FvnLabelContent[] contents) => FvnLabelIssuer.Issue(
        new FixedLabelIdAllocator(), "VN2W", FvnLabelCodec.CategoryComponent, FvnLabelCodec.TypeCarton,
        Part, contents, "test-component-label", "qc", shortQr: true).QrText;

    [Fact] public void BadQrIsRejected() => Assert.Equal(CorqScanStatus.Err, Run("a|b|c", Lot()).Status);

    [Fact] public void DuplicateScanIsRejected() =>
        Assert.Equal(CorqScanStatus.Duplicate, Run("FVN1|L1|1", Lot(), seq: k => k == "L1|1" ? 2 : 0).Status);

    [Fact] public void UnknownLotIsRejected() => Assert.Equal(CorqScanStatus.Err, Run("L1", new DataTable()).Status);

    [Fact] public void OtherPartIsRejected() => Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(part: "OTHER")).Status);

    [Fact] public void StockOutsidePartAreaOrNotAvailableIsRejected()
    {
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(area: "FG")).Status);
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(state: "HOLD")).Status);
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(available: 0m)).Status);
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(slot: false)).Status);
    }

    [Fact] public void RequestAlreadyCoveredByQueueIsRejected() => Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(), remaining: 60m, queued: 60m).Status);

    [Fact] public void FullLotWithinRemainingIsOk()
    {
        var r = Run("L1", Lot(available: 40m), remaining: 60m);
        Assert.Equal(CorqScanStatus.Ok, r.Status); Assert.Equal(40m, r.PlanQty); Assert.Equal(7, r.FromSlotId); Assert.Equal(55L, r.MaterialLotId);
    }

    [Fact] public void LotLargerThanRemainingIsPartialWarn()
    {
        var r = Run("L1", Lot(available: 100m), remaining: 60m, queued: 10m);
        Assert.Equal(CorqScanStatus.Warn, r.Status); Assert.Equal(50m, r.PlanQty);
    }

    [Fact] public void FractionalAvailableIsFlooredToWholeUnits()
    {
        var r = Run("L1", Lot(available: 40.5m), remaining: 60m);
        Assert.Equal(CorqScanStatus.Warn, r.Status); Assert.Equal(40m, r.PlanQty);
    }

    [Fact] public void OnlyFractionalLeftIsRejected()
    {
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(available: 0.5m), remaining: 60m).Status);
        Assert.Equal(CorqScanStatus.Err, Run("L1", Lot(available: 40m), remaining: 0.5m).Status);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void FvnComponentQrResolvesHuAndAllocatesEveryLot(bool reference)
    {
        string qr = reference
            ? FvnLabelCodec.ReferencePrefix + "01JQ8X7K2M9ABCDEF012345678"
            : ComponentQr(new FvnLabelContent("L1", 20m, "PCS"), new FvnLabelContent("L2", 30m, "PCS"));
        DataTable hu = HuLots((55L, "L1", 20m, 20m, 7), (56L, "L2", 30m, 30m, 8));
        var result = CustomerOrderPartIssueScanValidator.Evaluate(qr, Part, 60m,
            _ => throw new InvalidOperationException("FVN QR must resolve HU, not call legacy LOT parser."), _ => 0, 0m, scanned =>
            {
                Assert.Equal(qr, scanned);
                return hu;
            });
        Assert.True(result.IsAccepted, result.Message);
        Assert.Equal("HU:90", result.ScanKey);
        Assert.Equal(50m, result.PlanQty);
        Assert.Equal(new[] { "L1", "L2" }, result.Allocations.Select(a => a.LotNo).ToArray());
        Assert.Equal(new long[] { 55, 56 }, result.Allocations.Select(a => a.MaterialLotId).ToArray());
    }

    [Fact] public void CompactComponentQrResolvesTheHuInsteadOfParsingItsPayloadAsLot()
    {
        string qr = ComponentQr(new FvnLabelContent("L1", 20m, "PCS"));
        Assert.StartsWith(FvnLabelCodec.CompactComponentPrefix, qr, StringComparison.Ordinal);
        var result = CustomerOrderPartIssueScanValidator.Evaluate(qr, Part, 60m,
            _ => throw new InvalidOperationException("Compact FVN QR must resolve HU."), _ => 0, 0m,
            _ => HuLots((55L, "L1", 20m, 20m, 7)));
        Assert.True(result.IsAccepted, result.Message);
        Assert.Single(result.Allocations);
        Assert.Equal("L1", result.Allocations[0].LotNo);
    }

    [Fact] public void FvnHuRejectsAnyContentLotWithNoPartStock()
    {
        string qr = FvnLabelCodec.ReferencePrefix + "01JQ8X7K2M9ABCDEF012345678";
        DataTable hu = HuLots((55L, "L1", 20m, 20m, 7), (56L, "L2", 30m, 0m, 8));
        hu.Rows[1]["AreaCode"] = "FG";
        var result = CustomerOrderPartIssueScanValidator.Evaluate(qr, Part, 60m, _ => new DataTable(), _ => 0, 0m, _ => hu);
        Assert.Equal(CorqScanStatus.Err, result.Status);
        Assert.Contains("L2", result.Message, StringComparison.Ordinal);
    }
}

public sealed class CustomerOrderPartIfsOutboxWorkerTests
{
    private sealed class FakeOutbox : IIfsMoveOutbox
    {
        public List<IfsMoveEvent> Events = new List<IfsMoveEvent>();
        public List<string> Log = new List<string>();
        public bool ThrowOnUpdate;
        public IList<IfsMoveEvent> Claim(int batchSize, Guid lease) { foreach (var e in Events) e.LeaseToken = lease; return Events; }
        public void Acknowledge(long id, Guid lease, string ext) { if (ThrowOnUpdate) throw new InvalidOperationException("lease"); Log.Add("ACK:" + id + ":" + ext); }
        public void Fail(long id, Guid lease, string err, bool retry) { if (ThrowOnUpdate) throw new InvalidOperationException("lease"); Log.Add("FAIL:" + id + ":" + retry); }
    }

    private sealed class FakeClient : IIfsMoveClient
    {
        public Func<IfsMoveEvent, IfsMoveResult> Handler;
        public IfsMoveResult Move(IfsMoveEvent e) => Handler(e);
    }

    private static IfsMoveEvent Evt(long id) => new IfsMoveEvent { OutboxId = id, EventKey = "CORQ-MOVE-" + id, PartNo = "P", Quantity = 5m };

    [Fact] public void SuccessWithIdIsAcknowledged()
    {
        var box = new FakeOutbox(); box.Events.Add(Evt(1));
        var w = new CustomerOrderPartIfsOutboxWorker(box, new FakeClient { Handler = e => IfsMoveResult.Ok("IFS-9") });
        Assert.Equal(1, w.RunOnce());
        Assert.Equal(new[] { "ACK:1:IFS-9" }, box.Log);
    }

    [Fact] public void SuccessWithoutIdIsDeadNotAcknowledged()
    {
        var box = new FakeOutbox(); box.Events.Add(Evt(2));
        var w = new CustomerOrderPartIfsOutboxWorker(box, new FakeClient { Handler = e => new IfsMoveResult { Success = true } });
        w.RunOnce();
        Assert.Equal(new[] { "FAIL:2:False" }, box.Log);
    }

    [Fact] public void ExceptionIsRetryableAndDoesNotStopOtherEvents()
    {
        var box = new FakeOutbox(); box.Events.Add(Evt(3)); box.Events.Add(Evt(4));
        var w = new CustomerOrderPartIfsOutboxWorker(box, new FakeClient
        {
            Handler = e => { if (e.OutboxId == 3) throw new TimeoutException("t"); return IfsMoveResult.Ok("X"); }
        });
        Assert.Equal(2, w.RunOnce());
        Assert.Equal(new[] { "FAIL:3:True", "ACK:4:X" }, box.Log);
    }

    [Fact] public void ClientFailureKeepsItsRetryFlag()
    {
        var box = new FakeOutbox(); box.Events.Add(Evt(5));
        var w = new CustomerOrderPartIfsOutboxWorker(box, new FakeClient { Handler = e => IfsMoveResult.Fail("400", false) });
        w.RunOnce();
        Assert.Equal(new[] { "FAIL:5:False" }, box.Log);
    }

    [Fact] public void LeaseLostOnUpdateIsSwallowedAndNotCounted()
    {
        var box = new FakeOutbox { ThrowOnUpdate = true }; box.Events.Add(Evt(6));
        var w = new CustomerOrderPartIfsOutboxWorker(box, new FakeClient { Handler = e => IfsMoveResult.Ok("Z") });
        Assert.Equal(0, w.RunOnce());
    }
}

public sealed class IfsHttpMoveClientTests
{
    [Fact] public void PayloadEscapesAndUsesInvariantDecimal()
    {
        string json = IfsHttpMoveClient.BuildPayload(new IfsMoveEvent { EventKey = "K\"1", PartNo = "P", LotNo = "L", Quantity = 12.5m, FromLocationNo = "20-PART", ToLocationNo = "50-FG" });
        Assert.Contains("\"eventKey\":\"K\\\"1\"", json);
        Assert.Contains("\"quantity\":12.5,", json);
        Assert.Contains("\"movementType\":\"MOVE\"", json);
    }

    [Theory]
    [InlineData("{\"transactionId\":\"T-1\"}", "T-1")]
    [InlineData("{\"a\":1, \"transactionId\": 4521 }", "4521")]
    [InlineData("{\"transactionId\":null}", null)]
    [InlineData("{}", null)]
    public void ParseReadsConfiguredIdField(string body, string expected)
    {
        var r = new IfsHttpMoveClient("http://x", null).Parse(body);
        Assert.True(r.Success); Assert.Equal(expected, r.ExternalTransactionId);
    }
}

public sealed class CustomerOrderPartMigration267ContractTests
{
    private static string Sql => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "267_MES_CustomerOrderPartScreensAndDeliveryLink.sql"));

    [Fact] public void ReconciliationNoLongerHardCodesDeliveredQtyToZero()
    {
        Assert.DoesNotContain("CAST(0 AS decimal(19,6)) AS DeliveredQty", Sql);
        Assert.Contains("MES.FVN_DeliveryAllocation", Sql);
        Assert.Contains("AllocationStatus='POSTED'", Sql);
    }

    [Fact] public void RequeueOnlyTouchesDeadEvents() => Assert.Contains("WHERE OutboxId=@OutboxId AND Status='DEAD'", Sql);

    [Fact] public void FourRbacCodesAreSeeded()
    {
        foreach (string c in new[] { "MES.CORQ_RULE", "MES.CORQ_QUEUE", "MES.CORQ_ISSUE", "MES.CORQ_IFS_OUTBOX" }) Assert.Contains(c, Sql);
    }
}

public sealed class CustomerOrderPartMigration268ContractTests
{
    private static string Sql => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "268_MES_CustomerOrderPartFgReceiveConfirmation.sql"));

    [Fact] public void IssueGoesInTransitAndNeverStraightToAvailable()
    {
        Assert.Contains("@FromStockState='AVAILABLE',@ToStockState='BLOCKED'", Sql);
        Assert.DoesNotContain("@FromStockState='AVAILABLE',@ToStockState='AVAILABLE'", Sql);
        Assert.DoesNotContain("'QUARANTINE'", Sql);
    }

    [Fact] public void ReceiveReleasesBlockedToAvailableAtTheSameFgSlot()
    {
        Assert.Contains("@FromStockState='BLOCKED',@ToStockState='AVAILABLE'", Sql);
        Assert.Contains("@FromSlotId=@Slot,@ToSlotId=@Slot", Sql);
    }

    [Fact] public void ReceiveReplayIsAnsweredBeforeTheStatusChecks()
    {
        int replay = Sql.IndexOf("WHERE IdempotencyKey=@IdempotencyKey;", StringComparison.Ordinal);
        int full = Sql.IndexOf("62814", StringComparison.Ordinal);
        Assert.True(replay > 0 && full > replay);
    }

    [Fact] public void LegacyIssueLinesAreBackFilledAsReceivedWithoutLedgerMovement()
    {
        Assert.Contains("SET ReceivedQty=Quantity,ReceiveStatus=''RECEIVED''", Sql);
        Assert.Contains("MES.CORQ_RECEIVE", Sql);
    }

    [Fact] public void ReconciliationDoesNotCountInTransitAsDifference()
    {
        Assert.Contains("-ISNULL(t.InTransitQty,0)-", Sql);
        Assert.Contains("AS InTransitQty", Sql);
    }
}

public sealed class CustomerOrderPartMigration269ContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private static string Sql => Read("269_MES_CustomerOrderPartFgReturnAndReopen.sql");

    [Fact] public void ReturnMovesBlockedFgStockBackToAvailablePartSlot()
    {
        Assert.Contains("@FromSlotId=@FgSlot,@ToSlotId=@PartSlot", Sql);
        Assert.Contains("@FromStockState='BLOCKED',@ToStockState='AVAILABLE'", Sql);
        Assert.Contains("'CORQ_FG_RETURN'", Sql);
    }

    [Fact] public void OnlyTheUnreceivedQuantityCanBeReturned()
    {
        Assert.Contains("IF @ReturnedQty>@Qty-@Recv-@Ret", Sql);
        Assert.Contains("ReceivedQty+ReturnedQty<=Quantity", Sql);
    }

    [Fact] public void ReturnReplayIsAnsweredBeforeTheQuantityChecks()
    {
        int replay = Sql.IndexOf("WHERE IdempotencyKey=@IdempotencyKey;", StringComparison.Ordinal);
        int check = Sql.IndexOf("62916", StringComparison.Ordinal);
        Assert.True(replay > 0 && check > replay);
    }

    [Fact] public void RequestIsReopenedFromTheNetIssuedQuantity()
    {
        Assert.Contains("SUM(Quantity-ReturnedQty)", Sql);
        Assert.Contains("WHEN @Net>0 THEN 'PARTIAL' ELSE 'REQUESTED'", Sql);
    }

    [Fact] public void IssueCancelAndQueueCountNetQuantity()
    {
        Assert.Contains("ISNULL(SUM(Quantity-ReturnedQty),0)", Sql);
        Assert.Contains("SUM(l.Quantity-l.ReturnedQty) AS IssuedQty", Sql);
        Assert.Contains("@Qty=Quantity-ReturnedQty,@Recv=ReceivedQty", Sql);
    }

    [Fact] public void ReturnEventsNeverCountAsIssuedInTheDeliveryView()
    {
        Assert.Contains("o.IssueLineId=l.IssueLineId AND o.Direction='ISSUE'", Sql);
        Assert.Contains("'RETURN'", Sql);
    }

    [Fact] public void ReturnPermissionIsSeededAndTheWorklistHidesFinishedLines()
    {
        Assert.Contains("MES.CORQ_RETURN", Sql);
        Assert.Contains("l.ReceiveStatus NOT IN('RECEIVED','RETURNED')", Sql);
    }

    [Fact] public void ReceiveScreenUsesTheReceiveAndReturnProceduresWithStableKeys()
    {
        string form = Read("FormCustomerOrderPartReceive.source.txt");
        string svc = Read("CustomerOrderPartService.source.txt");
        string repo = Read("CustomerOrderPartRepository.source.txt");
        Assert.Contains("XÁC NHẬN NHẬN", form);
        Assert.Contains("TRẢ VỀ PART", form);
        Assert.Contains("KeyFor(", form);
        Assert.Contains("ReceiveFn = \"MES.CORQ_RECEIVE\"", svc);
        Assert.Contains("ReturnFn = \"MES.CORQ_RETURN\"", svc);
        Assert.Contains("MES.usp_FVN_CustomerOrderPartIssue_Receive", repo);
        Assert.Contains("MES.usp_FVN_CustomerOrderPartIssue_Return", repo);
        Assert.Contains("MES.vw_FVN_CustomerOrderPartReceiveWorklist", repo);
    }
}

public sealed class CustomerOrderPartImportHoldContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    // The patch texts sit inside N'' literals, so quotes are doubled in the file.
    private static string Sql => Read("273_MES_CustomerOrderPartImportHold.sql").Replace("''", "'");

    [Fact] public void UnresolvableOrderLinesHoldTheOpenRequestInsteadOfCancellingIt()
    {
        Assert.Contains("w.ResultCode IN('NO_RULE','CODE_NOT_FOUND','MULTIPLE_STOCK_PART','QTY_CONVERSION','INVALID_ROW','FG_DIRECT')", Sql);
        Assert.Contains("WHERE q.Status IN('REQUESTED','PARTIAL')", Sql);
        Assert.DoesNotContain("SET Status='CANCELLED'", Sql);
    }

    [Fact] public void HoldIsReleasedWhenTheOrderLineIsValidAgain()
    {
        Assert.Contains("SET ImportHoldCode=NULL,ImportHoldMessage=NULL,ImportHoldAtUtc=NULL", Sql);
        Assert.Contains("w.ResultCode IN('UNCHANGED','UPDATED','CHANGE_BLOCKED')", Sql);
    }

    [Fact] public void IssueIsRefusedWhileHeldButIdempotentReplayStillWorks()
    {
        Assert.Contains("THROW 62730,@HoldMsg,1", Sql);
        Assert.Contains("SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc", Sql);   // the check is inserted before the LOT lookup, after the replay branch
    }

    [Fact] public void ImportPatchIsAllOrNothingAndTheQueueShowsTheHold()
    {
        Assert.Contains("THROW 62732", Sql);
        Assert.Contains("q.ImportHoldCode,q.ImportHoldMessage,", Sql);
        Assert.Contains("ImportHoldCode", Read("FormCustomerOrderPartQueue.source.txt"));
    }
}
