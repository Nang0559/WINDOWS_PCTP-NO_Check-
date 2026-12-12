using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DataLifecycleContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ControlsMigrationNeverEnablesPurgeAndKeepsAuditAndHolds()
    {
        string sql = Read("284_MES_DataLifecycleControls.sql");
        Assert.Contains("PurgeAllowed bit NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Purge DEFAULT(0)", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("PurgeAllowed=1", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("DELETE FROM MES.FVN_Inventory", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_DataLifecycleAudit", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_DataHold_Place", sql, StringComparison.Ordinal);
        Assert.Contains("SYSTEM.DATA_HISTORY", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void HistorySearchIsBoundedAndSargable()
    {
        string sql = Read("285_MES_UnifiedHistorySearch.sql");
        Assert.Contains("THROW 63733", sql, StringComparison.Ordinal);
        Assert.Contains("@MaxRows>5000", sql, StringComparison.Ordinal);
        Assert.Contains("t.TransactionAtUtc>=@FromUtc AND t.TransactionAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.Contains("s.ScannedAtUtc>=@FromUtc AND s.ScannedAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("YEAR(t.", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void MenuUiAndFlowAreWiredToTheTwoNewFunctions()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        string flow = Read("ModuleFlowCatalog.source.cs");
        Assert.Contains("[\"menuUnifiedHistory\"] = \"SYSTEM.DATA_HISTORY\"", menu, StringComparison.Ordinal);
        Assert.Contains("[\"menuDataLifecycle\"] = \"SYSTEM.DATA_LIFECYCLE\"", menu, StringComparison.Ordinal);
        Assert.Contains("new FlowStage(\"menuUnifiedHistory\"", flow, StringComparison.Ordinal);
        Assert.Contains("new FlowStage(\"menuDataLifecycle\"", flow, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(FunctionCode, \"VIEW\")", Read("FormUnifiedHistory.source.cs"), StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(FunctionCode, \"EDIT\")", Read("FormDataLifecycleAdmin.source.cs"), StringComparison.Ordinal);
    }

    [Fact]
    public void HistoryAddsEventsGenealogyAndBoundedAcyclicLotTrace()
    {
        string sql = Read("286_MES_HistoryGenealogyAndLotTrace.sql");
        Assert.Contains("'MATERIAL_EVENT'", sql, StringComparison.Ordinal);
        Assert.Contains("'GENEALOGY'", sql, StringComparison.Ordinal);
        Assert.Contains("e.EventAtUtc>=@FromUtc AND e.EventAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.Contains("@MaxDepth>10", sql, StringComparison.Ordinal);
        Assert.Contains("NOT EXISTS(SELECT 1 FROM #Seen", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_History_LotTrace", Read("FormUnifiedHistory.source.cs") + Read("DataLifecycleRepository.source.cs"), StringComparison.Ordinal);
    }

    [Fact]
    public void HistorySearchDeliveryScanCarriesSiteAndHonoursSiteFilter()
    {
        string sql = Read("287_MES_HistorySearchDeliveryScanSite.sql");
        Assert.Contains("JOIN MES.FVN_DeliverySession ses ON ses.DeliverySessionId=s.DeliverySessionId", sql, StringComparison.Ordinal);
        Assert.Contains("'DELIVERY_SCAN',s.DeliveryScanId,s.ScannedAtUtc,ses.SiteCode", sql, StringComparison.Ordinal);
        Assert.Contains("AND (@SiteCode IS NULL OR ses.SiteCode=@SiteCode)", sql, StringComparison.Ordinal);
        Assert.Contains("s.ScannedAtUtc>=@FromUtc AND s.ScannedAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.Contains("@MaxRows>5000", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void UnifiedHistoryFormShowsTimelineAndKeepsMaxRowsEditorValid()
    {
        string form = Read("FormUnifiedHistory.source.cs");
        Assert.Contains("TraceTimelineControl", form, StringComparison.Ordinal);
        Assert.Contains("UnifiedHistoryTimeline.Build", form, StringComparison.Ordinal);
        // Giới hạn của SpinEdit phải được đặt TRƯỚC khi gán giá trị 500 (nếu không ô "Tối đa" bị kẹp về 1).
        int limits = form.IndexOf("_max.Properties.MaxValue = 5000", StringComparison.Ordinal);
        int value = form.IndexOf("_max.Value = 500", StringComparison.Ordinal);
        Assert.True(limits >= 0 && value > limits);
    }

    [Fact]
    public void HistorySearchAddsProductionAndOperationSourcesWithOwnZonesAndIndexes()
    {
        string sql = Read("288_MES_HistorySearchProductionAndOperations.sql");
        Assert.Contains("'PRODUCTION',pl.ProductionLotId,pl.ProducedAtUtc,pl.SiteCode", sql, StringComparison.Ordinal);
        Assert.Contains("'OPERATION',e.OperationExecutionId,e.CompletedAtUtc,pl.SiteCode", sql, StringComparison.Ordinal);
        Assert.Contains("pl.ProducedAtUtc>=@FromUtc AND pl.ProducedAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.Contains("e.CompletedAtUtc>=@FromUtc AND e.CompletedAtUtc<@ToUtc", sql, StringComparison.Ordinal);
        Assert.Contains("WHEN 'PRODUCTION' THEN @HotP WHEN 'OPERATION' THEN @HotO", sql, StringComparison.Ordinal);
        Assert.Contains("WHEN 'PRODUCTION' THEN @WarmP WHEN 'OPERATION' THEN @WarmO", sql, StringComparison.Ordinal);
        Assert.Contains("IX_FVN_ProductionLot_ProducedAt", sql, StringComparison.Ordinal);
        Assert.Contains("IX_FVN_OperationExecution_Completed", sql, StringComparison.Ordinal);
        Assert.Contains("@MaxRows>5000", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("PurgeAllowed=1", sql, StringComparison.Ordinal);
        // Các nguồn cũ không bị mất khi thay thân thủ tục.
        foreach (string source in new[] { "'LEDGER'", "'DELIVERY_SCAN'", "'MATERIAL_EVENT'", "'GENEALOGY'" })
            Assert.Contains(source, sql, StringComparison.Ordinal);
        string rollback = Read("288_ROLLBACK.sql");
        Assert.Contains("DROP INDEX IX_FVN_ProductionLot_ProducedAt", rollback, StringComparison.Ordinal);
        // Phần khôi phục thủ tục (trước khi bỏ chỉ mục) không còn nguồn mới.
        string restored = rollback.Substring(0, rollback.IndexOf("DROP INDEX", StringComparison.Ordinal));
        Assert.DoesNotContain("'PRODUCTION'", restored, StringComparison.Ordinal);
        Assert.DoesNotContain("'OPERATION'", restored, StringComparison.Ordinal);
        Assert.Contains("'MATERIAL_EVENT'", restored, StringComparison.Ordinal);
    }

    [Fact]
    public void LedgerClassifierCoversEveryMovementTypeAllowedByTheLedgerConstraint()
    {
        string ddl = Read("002_MES_InventoryProductionGenealogy.sql");
        int at = ddl.IndexOf("CK_MES_InvTxn_Type CHECK(MovementType IN(", StringComparison.Ordinal);
        Assert.True(at >= 0);
        int open = ddl.IndexOf('(', at + "CK_MES_InvTxn_Type CHECK(MovementType IN".Length - 1);
        string list = ddl.Substring(open + 1, ddl.IndexOf(')', open) - open - 1);
        string[] values = list.Split(',');
        Assert.Equal(10, values.Length);
        string classifier = Read("LedgerMovementClassifier.source.cs");
        foreach (string raw in values)
        {
            string value = raw.Trim().Trim('\'');
            Assert.Contains("\"" + value + "\"", classifier, StringComparison.Ordinal);
        }
        Assert.Contains("\"PROD_RECEIPT\", new Entry(TraceNodeKind.Production", classifier, StringComparison.Ordinal);
        Assert.Contains("\"ADJUST_OUT\",   new Entry(TraceNodeKind.StockOut", classifier, StringComparison.Ordinal);
    }

    [Fact]
    public void UnifiedHistoryFormRendersProductionOperationAndUsesClassifier()
    {
        string form = Read("FormUnifiedHistory.source.cs");
        Assert.Contains("LedgerMovementClassifier.Kind(type)", form, StringComparison.Ordinal);
        Assert.Contains("case \"PRODUCTION\":", form, StringComparison.Ordinal);
        Assert.Contains("case \"OPERATION\":", form, StringComparison.Ordinal);
        Assert.DoesNotContain("StartsWith(\"PRODUC\")", form, StringComparison.Ordinal);
    }
}
