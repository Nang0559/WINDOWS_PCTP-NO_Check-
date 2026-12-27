using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards cho giao diện Shell: icon menu / ribbon đổi màu theo skin DevExpress, và trang chủ chỉ hiển thị
/// việc theo quyền của tài khoản (không còn biểu đồ giao hàng IFS của hệ thống cũ).
/// </summary>
public sealed class ShellHomeContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Icons_FollowTheActiveSkin_NotAFixedColor()
    {
        string theme = Read("ShellTheme.source.cs");
        Assert.Contains("DXSkinColors.ForeColors.ControlText", theme);
        Assert.DoesNotContain("#64748B", theme, StringComparison.OrdinalIgnoreCase);

        string shell = Read("Main_APP.source.cs");
        Assert.DoesNotContain("#64748B", shell, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("PCTP.Shell.UI.ShellTheme.Create(", shell);

        // Đổi skin => dựng lại toàn bộ icon (menu, ribbon, thanh hệ thống, thẻ trang chủ).
        string themeMenu = Read("sitesync/Main_APP.Theme.cs");
        Assert.Contains("RefreshThemedIcons();", themeMenu);
        Assert.Contains("_systemInfo.ApplyIcons();", shell);
        Assert.Contains("_fgHome.ApplyTheme();", shell);
    }

    [Fact]
    public void EveryMenuItem_GetsAnIcon_FromTheSameSet()
    {
        string shell = Read("Main_APP.source.cs");
        Assert.Contains("AssignDefaultMenuIcons(accordionControl.Elements", shell);
        string theme = Read("ShellTheme.source.cs");
        Assert.Contains("return isGroup ? Folder : Document;", theme);   // luôn có icon, không mục nào trống
    }

    [Fact]
    public void Ribbon_HasNavigationThemeAndSystemGroups_WithIcons()
    {
        string designer = Read("Main_APP.Designer.source.cs");
        Assert.Contains("ribbonPageGroupNavigation.Text = \"Điều hướng\"", designer);

        string themeMenu = Read("sitesync/Main_APP.Theme.cs");
        Assert.Contains("private void InstallRibbonIcons()", themeMenu);
        Assert.Contains("SetRibbonIcon(NHBarButtonItem", themeMenu);
        Assert.Contains("SetRibbonIcon(XHBarButtonItem", themeMenu);
        Assert.Contains("SetRibbonIcon(_themeMenu", themeMenu);
        Assert.Contains("ribbonPageGroupSystemInfo", themeMenu);

        string shell = Read("Main_APP.source.cs");
        Assert.Contains("InstallRibbonIcons();", shell);
    }

    [Fact]
    public void Home_NoLongerReadsLegacyIfsCustomerOrderCharts()
    {
        // Bỏ các dòng comment (// và ///): chỉ kiểm tra code thật.
        string controller = Regex.Replace(Read("MainAppDashboardController.source.cs"), @"(?m)^[ \t]*//.*$", "");
        Assert.DoesNotContain("CUSTOMER_ORDER_JOIN", controller);
        Assert.DoesNotContain("ChartControl", controller);
        Assert.DoesNotContain("IFSPROVIDER", controller);

        string designer = Read("Main_APP.Designer.source.cs");
        Assert.DoesNotContain("CharHVN", designer);
        Assert.DoesNotContain("CharYMVN", designer);
        Assert.DoesNotContain("Giao hàng MP", designer);

        // Thanh KPI cũ trùng hoàn toàn với dải "Việc cần xử lý" nên không dựng nữa.
        string shell = Read("Main_APP.source.cs");
        Assert.DoesNotContain("_dashboardFactory.Create(", shell);
    }

    [Theory]
    [InlineData("SHIPPING.DISPATCH")]
    [InlineData("WAREHOUSE.RECEIPT")]
    [InlineData("WAREHOUSE.STOCK_VIEW")]
    [InlineData("QUALITY.RETURN")]
    public void RoleInsightPanel_ShowsATabOnlyWithThePermission(string permission)
    {
        string panel = Read("WmsRoleInsightPanel.source.cs");
        Assert.Matches("CreateWidget\\(\\s*\"" + Regex.Escape(permission) + "\"", panel);
        Assert.Contains("_widgets.Where(x => x.Allowed).ToArray()", panel);
        Assert.Contains("if (!Has(widget.Permission))", panel);   // kiểm quyền lại lúc bấm đúp mở màn hình
    }

    [Fact]
    public void RoleInsightPanel_OnlyQueriesAllowedTabs_AndNeverPromptsForSite()
    {
        string panel = Read("WmsRoleInsightPanel.source.cs");
        Assert.Contains("using (ActiveSiteStore.NoPrompt())", panel);
        Assert.Contains("_widgets.Where(x => x.Allowed)", panel);
        Assert.Contains("catch (SiteNotSelectedException)", panel);
        Assert.DoesNotMatch(@"Color\.(White|WhiteSmoke)", panel);   // màu nền / chữ do skin quyết định
    }

    [Fact]
    public void Home_LoadsNumbersAtStartup_NotOnlyAfterRefresh()
    {
        string shell = Read("Main_APP.source.cs");
        Match load = Regex.Match(shell, @"private void Main_APP_Load\(.*?\n        }", RegexOptions.Singleline);
        Assert.True(load.Success);
        Assert.Contains("_fgHome.RefreshData();", load.Value);
        Assert.Contains("_insights.RefreshData();", load.Value);
    }

    [Fact]
    public void FgHomePanel_UsesSkinColors()
    {
        string home = Read("WmsFgHomePanel.source.cs");
        Assert.Contains("public void ApplyTheme()", home);
        Assert.DoesNotContain("Color.White", home);
        Assert.DoesNotContain("Color.FromArgb(246, 248, 250)", home);
        Assert.Contains("using (ActiveSiteStore.NoPrompt())", home);
    }
}
