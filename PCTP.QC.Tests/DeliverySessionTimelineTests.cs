using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionTimelineTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void TimelineProcedureReadsOnlySessionScanAllocationAndPostingEvents()
    {
        string sql = Read("322_MES_DeliverySessionTimelineReadOnly.sql");
        Assert.Contains("MES.FVN_DeliverySession", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_DeliverySessionLine", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_DeliveryScan", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_DeliveryAllocation", sql, StringComparison.Ordinal);
        Assert.Contains("FIFO_ALLOCATED", sql, StringComparison.Ordinal);
        Assert.Contains("STOCK_ISSUED", sql, StringComparison.Ordinal);
        Assert.Contains("PostedAtUtc IS NOT NULL", sql, StringComparison.Ordinal);
        Assert.Contains("d.ScanStatus IN(''RECEIVED'',''ACCEPTED'',''ALLOCATED'',''POSTED'')", sql, StringComparison.Ordinal);
        Assert.Contains("IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='322')", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE MES.FVN_DeliverySession", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM MES.FVN_Delivery", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void RepositoryAndServiceScopeTimelineToTheSelectedSession()
    {
        string repository = Read("DeliverySessionReadModelRepository.lifecycle.source.cs");
        Assert.Contains("LoadTimeline(Guid deliverySessionId)", repository, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_DeliverySession_Timeline", repository, StringComparison.Ordinal);
        Assert.Contains("@DeliverySessionId", repository, StringComparison.Ordinal);

        string service = Read("PhieuService.timeline.source.cs");
        Assert.Contains("LoadDeliverySessionTimeline(DeliverySessionContext session)", service, StringComparison.Ordinal);
        Assert.Contains("DemandShippingSite(\"VIEW\")", service, StringComparison.Ordinal);
        Assert.Contains("session.SiteCode", service, StringComparison.Ordinal);
        Assert.Contains("session.CustomerNo", service, StringComparison.Ordinal);
        Assert.Contains("_deliverySessionRepository.LoadTimeline(session.DeliverySessionId)", service, StringComparison.Ordinal);
    }

    [Fact]
    public void DeliveryDocumentHasItsOwnInformationAndTraceabilityTab()
    {
        string form = Read("DeliverySessionExecutionForm.source.cs");
        Assert.Contains("new TabPage(\"Lịch sử / truy vết\")", form, StringComparison.Ordinal);
        Assert.Contains("LoadTimeline()", form, StringComparison.Ordinal);
        Assert.Contains("_service.LoadDeliverySessionTimeline(_session)", form, StringComparison.Ordinal);
        Assert.Contains("Text = \"Đóng\"", form, StringComparison.Ordinal);
        Assert.Contains("SetSessionActionsEnabled(false)", form, StringComparison.Ordinal);
        Assert.Contains("if (_sessionChanged) DialogResult = DialogResult.OK", form, StringComparison.Ordinal);
    }
}
