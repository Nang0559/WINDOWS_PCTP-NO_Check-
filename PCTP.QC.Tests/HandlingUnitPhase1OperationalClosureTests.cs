using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitPhase1OperationalClosureTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Phase1MigrationIsSql2016CompatibleAndAddsTheMissingOperationApi()
    {
        string sql = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        string executableSql = Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", executableSql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("usp_FVN_HandlingUnitOperation_Create", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnitOperation_AddLine", sql, StringComparison.Ordinal);
        Assert.Contains("AddedBy", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnitOperation_CreateOutput", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnitOperation_Cancel", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnit_LabelPrintRequest", sql, StringComparison.Ordinal);
        Assert.Contains("@LotType=LotType", sql, StringComparison.Ordinal);
        Assert.Contains("60034", sql, StringComparison.Ordinal); // FG production lot registration is mandatory
        Assert.Contains("60036", sql, StringComparison.Ordinal); // source label must match registered FG code
        Assert.Contains("60012", sql, StringComparison.Ordinal); // operation create idempotency
        Assert.Contains("60023", sql, StringComparison.Ordinal); // line idempotency
        Assert.Contains("60040", sql, StringComparison.Ordinal); // audited cancellation
        Assert.Contains("usp_FVN_HandlingUnit_LabelPrintComplete", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_ComponentReceiptHandlingUnitAllocation", sql, StringComparison.Ordinal);
        Assert.Contains("60065", sql, StringComparison.Ordinal); // partial receipt requires a label template
        Assert.Contains("60069", sql, StringComparison.Ordinal); // receipt HU allocation helper is single-use
        Assert.Contains("@ReceiptLineId bigint", sql, StringComparison.Ordinal); // receipt HU helper binds a real posted receipt line
        Assert.Contains("@AllowPartial=@AllowPartial", sql, StringComparison.Ordinal); // delivery strict/partial contract reaches preflight
        Assert.Contains("60078", sql, StringComparison.Ordinal); // legacy tem backfill refuses any issued LOT
        Assert.Contains("60079", sql, StringComparison.Ordinal); // legacy tem backfill requires whole-LOT on-hand evidence
        Assert.Contains("LifecycleState", sql, StringComparison.Ordinal); // idempotent backfill verifies lifecycle state
    }

    [Fact]
    public void OperationPostingAndCancellationCannotBypassTransactionalApis()
    {
        string migration299 = Read("299_MES_HandlingUnitPhysicalStatusAndOperationPosting.sql");
        string migration300 = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        Assert.Contains("FVN_HU_OPERATION_POST", migration299, StringComparison.Ordinal);
        Assert.Contains("FVN_HU_OPERATION_CANCEL", migration300, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUOperation_CommandGuard", migration300, StringComparison.Ordinal);
        Assert.Contains("60045", migration300, StringComparison.Ordinal); // operation delete forbidden
        Assert.Contains("60046", migration300, StringComparison.Ordinal); // direct POST forbidden
        Assert.Contains("60047", migration300, StringComparison.Ordinal); // direct CANCEL forbidden
        Assert.Contains("60048", migration300, StringComparison.Ordinal); // operation identity immutable
        Assert.Contains("60076", migration300, StringComparison.Ordinal); // delivery confirmation prerequisite
        Assert.Contains("59954", migration299, StringComparison.Ordinal); // output QR print must complete before posting
    }

    [Fact]
    public void NewHuGetsLifecycleAndImmutableQrIdentity()
    {
        string sql = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        Assert.Contains("tr_FVN_HandlingUnit_LifecycleBaseline", sql, StringComparison.Ordinal);
        Assert.Contains("M300-BACKFILL-", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('NONE','LEGACY_UNCLASSIFIED','STATUS_CORRECTED')", sql, StringComparison.Ordinal);
        Assert.Contains("M300-HU-CREATED-", sql, StringComparison.Ordinal);
        Assert.Contains("FVN-HU:", sql, StringComparison.Ordinal);
        Assert.Contains("60036", sql, StringComparison.Ordinal);
        Assert.Contains("VOID", sql, StringComparison.Ordinal); // cancelled draft outputs never recycle QR
    }

    [Fact]
    public void ReceiptIssueConsumptionDeliveryAndNgReturnAreLifecycleBound()
    {
        string sql = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        foreach (string name in new[]
        {
            "tr_FVN_ComponentReceiptLine_HULifecycle",
            "tr_FVN_ProductionOutputReceipt_HULifecycle",
            "tr_FVN_HandlingUnitMaterialEvent_Lifecycle",
            "tr_FVN_DeliveryAllocation_HULifecycle",
            "tr_FVN_ComponentNgReturnLine_HULifecycle"
        })
            Assert.Contains(name, sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentLot_SyncTemHandlingUnit", sql, StringComparison.Ordinal);

        Assert.Contains("60051", sql, StringComparison.Ordinal); // posted receipt line cannot bypass HU mapping
        Assert.Contains("60060", sql, StringComparison.Ordinal); // issue whole HU only
        Assert.Contains("60061", sql, StringComparison.Ordinal); // consume whole HU only
        Assert.Contains("60064", sql, StringComparison.Ordinal); // return whole HU only
        Assert.Contains("RELEASED_FROM_HOLD", sql, StringComparison.Ordinal); // same HU restored
        Assert.Contains("REPLACEMENT_ISSUE", sql, StringComparison.Ordinal);
        Assert.Contains("IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') THEN e.Quantity ELSE -e.Quantity", sql, StringComparison.Ordinal);
        Assert.Contains("AFTER INSERT,UPDATE", sql, StringComparison.Ordinal); // direct posted receipt/delivery writes are guarded
        Assert.Contains("60071", sql, StringComparison.Ordinal); // whole HU delivery scan
        Assert.Contains("60072", sql, StringComparison.Ordinal); // whole HU delivery allocation
        Assert.Contains("60073", sql, StringComparison.Ordinal); // historical partial HU delivery blocks cutover
        Assert.Contains("FVN_HU_DELIVERY_CONFIRM", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Delivery_Confirm", sql, StringComparison.Ordinal);
        Assert.Contains("60074", sql, StringComparison.Ordinal); // confirm verifies all allocation rows after cursor
        Assert.Contains("NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation pending", sql, StringComparison.Ordinal); // transition only after final row
    }

    [Fact]
    public void ReconciliationAndActivationGateCoverPhase1Cutover()
    {
        string sql = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        Assert.Contains("vw_FVN_HandlingUnitInventoryReconciliation", sql, StringComparison.Ordinal);
        Assert.Contains("CanonicalOnHandQty", sql, StringComparison.Ordinal);
        Assert.Contains("VarianceQty", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnit_Phase1Activate", sql, StringComparison.Ordinal);
        Assert.Contains("LEGACY_HU_TRANSFORM_MODE", sql, StringComparison.Ordinal);
        Assert.Contains("60082", sql, StringComparison.Ordinal); // unclassified HU blocks cutover
        Assert.Contains("60086", sql, StringComparison.Ordinal); // legacy open transforms block cutover
        Assert.Contains("60088", sql, StringComparison.Ordinal); // pending receipt source HU mismatch blocks cutover
        Assert.Contains("60091", sql, StringComparison.Ordinal); // receipt without HU mapping/audit blocks cutover
        Assert.Contains("60096", sql, StringComparison.Ordinal); // partial receipt label must be printed
        Assert.Contains("60092", sql, StringComparison.Ordinal); // FG quantity mismatch blocks cutover
        Assert.Contains("60093", sql, StringComparison.Ordinal); // partial WIP/NG history blocks cutover
        Assert.Contains("60094", sql, StringComparison.Ordinal); // delivery lifecycle mismatch blocks cutover
        Assert.Contains("60095", sql, StringComparison.Ordinal); // legacy transform must really be BLOCK
        Assert.Contains("PostedDeliveryPartialHuCount", sql, StringComparison.Ordinal);
        Assert.Contains("UnresolvedGeneratedHuPrintCount", sql, StringComparison.Ordinal);
        Assert.Contains("60075", sql, StringComparison.Ordinal); // latest generated HU label must be printed
        Assert.Contains("60077", sql, StringComparison.Ordinal); // WIP issue requires a printed generated HU QR
        Assert.Contains("60078", sql, StringComparison.Ordinal); // delivery requires a printed generated HU QR
        Assert.Contains("60079", sql, StringComparison.Ordinal); // FG receipt requires a printed generated HU QR
        Assert.Contains("60089", sql, StringComparison.Ordinal); // cutover blocks pending HU delivery allocations
        Assert.Contains("60099", sql, StringComparison.Ordinal); // posted shipment/FG receipt requires canonical inventory transaction
        Assert.Contains("PendingDeliveryHuAllocationCount", sql, StringComparison.Ordinal);
        Assert.Contains("60074", sql, StringComparison.Ordinal); // full HU allocation is checked at delivery confirmation
    }

    [Fact]
    public void ComponentReceiptReturnsTheActualHuIdentityToTheServiceLayer()
    {
        string repository = Read("ComponentReceivingRepository.source.cs");
        string service = Read("ComponentReceivingService.source.cs");
        Assert.Contains("ReceivedHandlingUnitId", repository, StringComparison.Ordinal);
        Assert.Contains("ReceivedHandlingUnitQr", repository, StringComparison.Ordinal);
        Assert.Contains("ReceivedLabelPrintId", repository, StringComparison.Ordinal);
        Assert.Contains("@LabelTemplateCode", repository, StringComparison.Ordinal);
        Assert.Contains("result.ReceivedHandlingUnitId", service, StringComparison.Ordinal);
        Assert.Contains("result.ReceivedHandlingUnitQr", service, StringComparison.Ordinal);
        Assert.Contains("result.ReceivedHandlingUnitLifecycleState", service, StringComparison.Ordinal);
        Assert.Contains("LabelLayoutStore.GetVersion", service, StringComparison.Ordinal);
    }

    [Fact]
    public void PartialReceiptPrintsImmediatelyAndCanBeReprintedAfterClosingTheReceivingForm()
    {
        string scan = Read("FormKiemKeHangVeScan.source.cs");
        string reprint = Read("FormComponentHuLabelReprint.source.cs");
        string printer = Read("ComponentTemLabelPrinter.source.cs");
        Assert.Contains("PrintPendingReceiptLabel", scan, StringComparison.Ordinal);
        Assert.Contains("PrintPendingCartons", scan, StringComparison.Ordinal);
        Assert.Contains("quét lại đúng QR tem nguồn", scan, StringComparison.Ordinal);
        Assert.Contains("DemandActionAndScope", reprint, StringComparison.Ordinal);
        Assert.Contains("FormHandlingUnitLabelHistory", reprint, StringComparison.Ordinal);
        Assert.Contains("PrintPendingCartons", printer, StringComparison.Ordinal);
        Assert.Contains("PrintPurpose", printer, StringComparison.Ordinal);
        Assert.Contains("REPRINT", printer, StringComparison.Ordinal);
    }

    [Fact]
    public void DiagnosticsAreReadOnlyAndMigrationHasNoAutomaticStockWrites()
    {
        string pre = Read("300_PRECHECK_READONLY.sql");
        string post = Read("300_POSTCHECK_READONLY.sql");
        string sql = Read("300_MES_HandlingUnitPhase1OperationalClosure.sql");
        Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", sql, StringComparison.OrdinalIgnoreCase);
        // Thân thủ tục (chạy lúc vận hành) được phép cập nhật tồn; lệnh chạy ngay khi migrate thì không.
        foreach (var batch in System.Text.RegularExpressions.Regex.Split(sql, @"(?m)^GO[ \t]*\r?$"))
            if (!System.Text.RegularExpressions.Regex.IsMatch(TestSourceText.SqlCode(batch).TrimStart(), @"^(ALTER|CREATE)\s+(PROCEDURE|TRIGGER)\b"))
                Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", batch, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("300_APPLIED", post, StringComparison.Ordinal);
        Assert.Contains("300_PARTIAL_OBJECTS", pre, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT ", pre, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE ", pre, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE ", pre, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("INSERT ", post, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE ", post, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE ", post, StringComparison.OrdinalIgnoreCase);
        string rollback = Read("300_ROLLBACK.sql");
        Assert.Contains("60102", rollback, StringComparison.Ordinal); // overwritten pre-migration APIs have no trusted snapshot
        Assert.Contains("ROLLBACK BLOCKED", rollback, StringComparison.Ordinal);
        Assert.DoesNotContain("DROP TRIGGER", rollback, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DROP TABLE", rollback, StringComparison.OrdinalIgnoreCase);
    }
}
