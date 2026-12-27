using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards: đổi Site làm việc đi qua MỘT chốt chặn trong ActiveSiteStore.Set, để màn nghiệp vụ mở dưới Site cũ
/// không bị ghi nhầm sang Site mới (nhiều Site dùng chung một máy, không đóng/mở lại phần mềm).
/// </summary>
public sealed class SiteChangeGuardContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Set_AsksTheGuardOnlyWhenSwitchingFromAnExistingSite_AndBeforeStoringTheNewOne()
    {
        string ctx = Read("ISiteContext.source.cs");
        Match set = Regex.Match(ctx, @"public static bool Set\(string siteCode, object source\).*?\n        \}\r?\n", RegexOptions.Singleline);
        Assert.True(set.Success, "ActiveSiteStore.Set(string, object) phải trả bool.");
        string body = set.Value;
        Assert.Contains("before != null && value != null", body);               // đặt lần đầu và Clear() không qua chốt
        Assert.Contains("if (!guard(before, value, source)) return false;", body);
        Assert.True(body.IndexOf("guard(before", StringComparison.Ordinal) < body.IndexOf("_current = value;", StringComparison.Ordinal),
            "Chốt phải chạy TRƯỚC khi lưu Site mới.");
        Assert.Contains("_guardDepth == 0", body);                              // không gọi lồng chính nó
        Assert.Contains("public static void Clear() { Set(null, null); }", ctx);
    }

    [Fact]
    public void Shell_RegistersTheGuardPerSession_AndRemovesItOnExit()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("ActiveSiteStore.ChangeGuard = GuardSiteChange;", menu);
        Assert.True(menu.IndexOf("ActiveSiteStore.ChangeGuard = null;", StringComparison.Ordinal) <
                    menu.IndexOf("ActiveSiteStore.Clear();", StringComparison.Ordinal),
            "Gỡ chốt của phiên trước trước khi Clear.");

        string shell = Read("Main_APP.source.cs");
        Assert.Contains("private bool GuardSiteChange(string currentSite, string targetSite, object source)", shell);
        Assert.Contains("InvokeRequired", shell);                               // Set có thể được gọi từ luồng nền
        Assert.Contains("OpenBusinessForms(sourceForm)", shell);                // form gây đổi được miễn
        // Nút Site chỉ gọi Set: chốt nằm ở Set nên không được hỏi hai lần.
        Match change = Regex.Match(shell, @"private void ChangeWorkingSite\(\).*?\n        \}\r?\n", RegexOptions.Singleline);
        Assert.True(change.Success);
        Assert.DoesNotContain("ConfirmCloseBusinessFormsForSiteChange", change.Value);
        Assert.Contains("ActiveSiteStore.Set(target);", change.Value);
    }

    [Fact]
    public void ChangingSite_ReloadsTheHomeDashboard_BecauseStockAndQrSummaryDependOnSite()
    {
        string shell = Read("Main_APP.source.cs");
        Match refresh = Regex.Match(shell, @"private void RefreshSiteScopedWidgets\(\).*?\n        \}\r?\n", RegexOptions.Singleline);
        Assert.True(refresh.Success);
        Assert.Contains("_dashboard.Refresh();", refresh.Value);
    }

    // Các form MesPlanning truyền Site tường minh cho service (AuthorizationGuard.DemandScope(function, "SITE", site, site)),
    // không đọc ISiteContext: đổi ô Site ở đây không được ghi vào Site làm việc của phiên.
    [Theory]
    [InlineData("sitesync/FormDieuHanhSanXuat.cs", "_siteLookup = new PCTP.Shared.MesControls.FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/FormChungTuKhoLinhKien.cs", "_site = new FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/FormYeuCauVaXuatLinhKien.cs", "_site = new FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/FormTruyXuatLinhKien.cs", "_site = new FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/FormProductionPlanWorkflow.cs", "_site = new FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/ProductionPlanTargetPanel.cs", "_site = new FvnSiteLookupEdit { SyncActiveSite = false }")]
    [InlineData("sitesync/FormMesFgControlTower.cs", "_filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false }")]
    [InlineData("sitesync/FormMesComponentControlTower.cs", "_filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false }")]
    [InlineData("sitesync/FormMesFgFlowConsole.cs", "_filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false }")]
    [InlineData("sitesync/FormMesProductionControlTower.cs", "new PCTP.Shared.MesControls.FvnSiteDateRangeFilterControl { SyncActiveSite = false }")]
    public void ExplicitSiteMesForms_DoNotWriteTheirSiteBoxIntoTheSessionSite(string file, string expected)
    {
        Assert.Contains(expected, Read(file));
    }

    [Fact]
    public void SiteDateRangeFilter_ExposesSyncActiveSite_ToItsInnerLookup()
    {
        string src = Read("sitesync/FvnSiteDateRangeFilterControl.cs");
        Assert.Contains("public bool SyncActiveSite", src);
        Assert.Contains("_site.SyncActiveSite = value;", src);
    }
}
