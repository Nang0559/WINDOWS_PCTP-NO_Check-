using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards: menu chỉ hiện mục tài khoản mở được. Mục không có trong MenuFunctionMap luôn hiện dù Quyền = 0.
/// </summary>
public sealed class MenuAuthorizationContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Theory]
    [InlineData("menuSalesPartInventoryVariant", "MES.IFS_MAP_CENTER")]
    [InlineData("menuSalesPartManagement", "MES.SALES_PART_OVERRIDE")]
    [InlineData("menuMaBoPhan4", "MES.SITE_DEPARTMENT_LINE")]
    [InlineData("menuMaChuyen5Va3", "MES.SITE_DEPARTMENT_LINE")]
    [InlineData("menuMaHangTheoChuyen", "MES.PRODUCTION_LINE_PART")]
    public void MasterAndPackingItems_AreHiddenWithoutViewPermission(string item, string function)
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Matches(new Regex(@"\[""" + item + @"""\]\s*=\s*""" + Regex.Escape(function) + @""""), menu);
    }

    [Fact]
    public void RetiredStandalonePackingItem_IsNotCreated()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.DoesNotContain("CreateMenuItem(\"menuHandlingUnitPacking\"", menu);
    }

    [Fact]
    public void FlowItem_DoesNotKeepAGroupAlone_ButAccountItemsDo()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("flow.Visible = hasBusinessItem;", menu);
        Assert.Contains("!IsFlowItem(child) && !IsAccountMenuItem(child)", menu);
        Assert.Contains("item.Visible = children.Any(child => child.Visible && !IsFlowItem(child));", menu);
    }

    [Fact]
    public void AccountWithoutAnySite_DoesNotSeeSiteScopedItems()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("_accountSiteCount == 0 && SiteScopedMenuItems.Contains(", menu);
        Assert.Contains("_accountSiteCount = sites.Count;", menu);
        // Không biết số Site (-1: lỗi đọc) thì không ẩn: handler vẫn chặn khi mở.
        Assert.Contains("private int _accountSiteCount = -1;", menu);
    }

    [Fact]
    public void ThemeMenu_IsInNavigation_AndRemembersTheChoicePerAccount()
    {
        string theme = Read("sitesync/Main_APP.Theme.cs");
        Assert.Contains("new BarCheckItem", theme);
        Assert.Contains("UserLookAndFeel.Default.SetSkinStyle(skinName)", theme);       // bấm là đổi skin ngay
        Assert.Contains("_themeGroup.ItemLinks.Add(_themeMenu);", theme);                // nhóm "Giao diện" riêng trên ribbon
        Assert.DoesNotContain("ribbonPageGroupNavigation.ItemLinks.Add(_themeMenu", theme);   // không nhét chung nhóm Điều hướng
        Assert.DoesNotContain("barSubItemNavigation.ItemLinks.Add(_themeMenu", theme);   // không lồng trong Navigation
        Assert.DoesNotContain("SkinBarSubItem", theme.Replace("SkinBarSubItem tự điền", ""));
        Assert.Contains("ThemePreferenceStore.Save(", theme);
        Assert.Contains("ThemePreferenceStore.Load(", theme);
        string shell = Read("Main_APP.source.cs");
        Assert.Contains("ApplySavedTheme();", shell);
        Assert.DoesNotContain("SetSkinStyle(\"Caramel\")", shell);   // mặc định nằm trong ApplySavedTheme
    }
}
