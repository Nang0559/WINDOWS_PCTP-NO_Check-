using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitLabelHistorySiteScopeTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void HistoryLookupValidatesQrBelongsToTheSelectedSite()
    {
        string service = Read("HandlingUnitLabelService.source.cs");
        Assert.Contains("ValidateHandlingUnitQrForSite(string siteCode, string qrPayload)", service, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_HandlingUnit_ResolveQr", service, StringComparison.Ordinal);
        Assert.Contains("@SiteCode", service, StringComparison.Ordinal);
        Assert.Contains("MatchKind", service, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitId", service, StringComparison.Ordinal);
    }

    [Fact]
    public void HistoryFormDemandsTraceabilityScopeBeforeQuery()
    {
        string form = Read("FormHandlingUnitLabelHistory.source.cs");
        Assert.Contains("AuthorizationGuard.DemandScope(\"REPORT.TRACEABILITY\", \"SITE\", _siteCode, _siteCode)", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.ValidateHandlingUnitQrForSite(_siteCode, qr)", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.LabelPrintHistoryByQr(qr)", form, StringComparison.Ordinal);
    }
}
