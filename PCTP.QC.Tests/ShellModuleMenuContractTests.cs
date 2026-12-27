using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-level guards for the module-based shell menu: seven standard groups in business order (stocktake is its own factory-wide module), a function-flow item at
/// the top of every group, every flow step pointing at a real menu item, and the quick menu search switched on.
/// </summary>
public sealed class ShellModuleMenuContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Top_level_groups_follow_the_standard_business_modules_in_order()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        int build = menu.IndexOf("private void BuildStandardMenus()", StringComparison.Ordinal);
        int clear = menu.IndexOf("mainAccordionGroup.Elements.Clear();", build, StringComparison.Ordinal);
        int firstAdd = menu.IndexOf("mainAccordionGroup.Elements.Add(_menuLinhKien)", build, StringComparison.Ordinal);
        // groups are detached first, then re-attached: an element can only belong to one group
        Assert.True(clear > build && clear < menu.IndexOf("_menuLinhKien = new", build, StringComparison.Ordinal));
        Assert.True(firstAdd > clear);
        string block = menu.Substring(firstAdd, 1200);
        var order = new[]
        {
            "mainAccordionGroup.Elements.Add(_menuLinhKien)",
            "mainAccordionGroup.Elements.Add(_menuSanXuat)",
            "mainAccordionGroup.Elements.Add(_menuThanhPham)",
            "mainAccordionGroup.Elements.Add(accordionControlElement22)",
            "mainAccordionGroup.Elements.Add(_menuKiemKe)",
            "mainAccordionGroup.Elements.Add(_menuNhapKhoQc)",
            "mainAccordionGroup.Elements.Add(_menuIfsMap)",
            "mainAccordionGroup.Elements.Add(_menuQuanTri)"
        }.Select(x => block.IndexOf(x, StringComparison.Ordinal)).ToArray();
        Assert.All(order, i => Assert.True(i >= 0));
        Assert.Equal(order.OrderBy(i => i).ToArray(), order);

        // the old "Cong Cu" root is dissolved: its items live in the module that uses them
        Assert.DoesNotContain("mainAccordionGroup.Elements.Add(accordionControlElement20)", menu, StringComparison.Ordinal);
    }

    [Fact]
    public void Customer_orders_and_global_reports_are_nested_in_their_owning_modules()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        int delivery = menu.IndexOf("accordionControlElement22.Elements.Add(_menuDonHangKhachHang)", StringComparison.Ordinal);
        int report = menu.IndexOf("_menuKiemKe.Elements.Add(accordionControlElement28)", StringComparison.Ordinal);
        int receiving = menu.IndexOf("_menuNhapKhoQc.Elements.Add(NHAccordionControlElement)", StringComparison.Ordinal);
        int defects = menu.IndexOf("_menuNhapKhoQc.Elements.Add(E_Trahang)", StringComparison.Ordinal);
        Assert.True(delivery > 0 && report > 0 && receiving > 0 && defects > receiving);
        Assert.DoesNotContain("mainAccordionGroup.Elements.Add(_menuDonHangKhachHang)", menu);
        Assert.DoesNotContain("mainAccordionGroup.Elements.Add(accordionControlElement28)", menu);
        Assert.Contains("Name = \"menuNhapKhoQc\"", menu);
        Assert.Contains("mainAccordionGroup.Elements.Add(_menuNhapKhoQc)", menu);
    }

    [Theory]
    [InlineData("menuLinhKien", "_menuLinhKien", "LinhKien")]
    [InlineData("menuKiemKe", "_menuKiemKe", "KiemKe")]
    [InlineData("menuSanXuat", "_menuSanXuat", "SanXuat")]
    [InlineData("menuThanhPham", "_menuThanhPham", "ThanhPham")]
    [InlineData("menuIfsMap", "_menuIfsMap", "Master")]
    [InlineData("menuQuanTri", "_menuQuanTri", "HeThong")]
    public void Every_module_group_starts_with_its_function_flow_item(string groupName, string variable, string moduleKey)
    {
        string menu = Read("Main_APP.Menu.source.cs");
        int group = menu.IndexOf("Name = \"" + groupName + "\"", StringComparison.Ordinal);
        Assert.True(group >= 0);
        int firstAdd = menu.IndexOf(variable + ".Elements.Add(", group, StringComparison.Ordinal);
        Assert.True(firstAdd >= 0);
        string line = menu.Substring(firstAdd, 120);
        if (moduleKey == "LinhKien")
        {
            // Nhóm Linh kiện có nhóm con: mục đầu là partOverview, mục sơ đồ chức năng nằm trong đó.
            Assert.StartsWith("_menuLinhKien.Elements.Add(partOverview)", line, StringComparison.Ordinal);
            Assert.Matches(@"\bpartOverview\b[^;]*CreateFlowItem\(ModuleFlowCatalog\.LinhKien\)", menu);
            return;
        }
        Assert.Contains("CreateFlowItem(ModuleFlowCatalog." + moduleKey + ")", line);
    }

    [Fact]
    public void Stocktake_is_a_factory_wide_module_not_part_of_the_component_group()
    {
        string shell = Read("Main_APP.source.cs");
        string catalog = Read("ModuleFlowCatalog.source.cs");
        foreach (var item in new[] { "menuMesStocktake", "menuMesStocktakeFlow", "menuMesStocktakeFlowConsole" })
        {
            Assert.Matches("AddMesMenuItem\\(_menuKiemKe[^\\n]*\"" + item + "\"", shell);
            Assert.DoesNotMatch("AddMesMenuItem\\(_menuLinhKien[^\\n]*\"" + item + "\"", shell);
        }

        int linhKien = catalog.IndexOf("[LinhKien] = new", StringComparison.Ordinal);
        int sanXuat = catalog.IndexOf("[SanXuat] = new", StringComparison.Ordinal);
        int kiemKe = catalog.IndexOf("[KiemKe] = new", StringComparison.Ordinal);
        int master = catalog.IndexOf("[Master] = new", StringComparison.Ordinal);
        Assert.True(linhKien >= 0 && sanXuat > linhKien && kiemKe > sanXuat && master > kiemKe);
        Assert.DoesNotContain("menuMesStocktake", catalog.Substring(linhKien, sanXuat - linhKien));
        Assert.Contains("menuMesStocktake\"", catalog.Substring(kiemKe, master - kiemKe));
    }

    [Fact]
    public void Delivery_group_has_the_flow_item_and_a_configuration_subgroup()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("accordionControlElement22.Elements.Add(CreateFlowItem(ModuleFlowCatalog.GiaoHang))", menu);
        Assert.Contains("Name = \"menuGiaoCauHinh\"", menu);
        // machine / time / label configuration moved out of the old tools group into delivery
        foreach (var element in new[] { "accordionControlElement24", "accordionControlElement21", "accordionControlElement19" })
            Assert.Contains("_menuGiaoCauHinh.Elements.Add(" + element + ")", menu);
        Assert.Contains("\"menuLabelCenter\"", menu.Substring(menu.IndexOf("_menuGiaoCauHinh.Elements.Add(accordionControlElement19)", StringComparison.Ordinal), 400));
    }

    [Fact]
    public void Fifo_configuration_is_a_system_wide_screen_with_per_action_permissions()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("_menuQuanTri.Elements.Add(accordionControlElement38)", menu);
        Assert.DoesNotContain("_menuGiaoCauHinh.Elements.Add(accordionControlElement38)", menu);
        Assert.Contains("[\"accordionControlElement38\"] = \"SYSTEM.FIFO_CONFIG\"", menu);

        string catalog = Read("ModuleFlowCatalog.source.cs");
        int system = catalog.IndexOf("[HeThong] = new", StringComparison.Ordinal);
        Assert.True(catalog.IndexOf("accordionControlElement38", StringComparison.Ordinal) > system);

        string repo = Read("FifoPolicyRepository.source.cs");
        Assert.Contains("Demand(isNew ? \"CREATE\" : \"EDIT\")", repo);
        Assert.Contains("Demand(\"DELETE\")", repo);
        Assert.Contains("AuthorizationGuard.DemandActionAndScope(FunctionCode, action, \"SITE\"", repo);
    }

    [Fact]
    public void Every_flow_step_points_at_a_menu_item_that_exists()
    {
        string catalog = Read("ModuleFlowCatalog.source.cs");
        string menu = Read("Main_APP.Menu.source.cs");
        string shell = Read("Main_APP.source.cs");
        var steps = Regex.Matches(catalog, "new FlowStage\\(\"(?<n>[A-Za-z0-9_]+)\"")
            .Cast<Match>().Select(m => m.Groups["n"].Value).ToList();
        Assert.NotEmpty(steps);

        foreach (var step in steps)
        {
            // Màn hình UI sản xuất (migration 066): tên mục dựng động "menuUiScreen_" + mã, gắn vào nhóm Sản xuất.
            bool dynamicProductionScreen =
                step.StartsWith(PCTP.Framework.UiLayout.UiMenuScreenKey.Prefix, StringComparison.Ordinal) &&
                PCTP.Framework.UiLayout.UiMenuScreenKey.IsProductionScreen(
                    step.Substring(PCTP.Framework.UiLayout.UiMenuScreenKey.Prefix.Length));
            bool known =
                dynamicProductionScreen ||
                Regex.IsMatch(menu, "CreateMenuItem\\(\\s*\"" + step + "\"") ||
                Regex.IsMatch(menu, @"CreateMenuItem\([^\r\n]*""" + Regex.Escape(step) + @"""") ||
                menu.Contains("_menuActions[\"" + step + "\"]") ||          // legacy designer elements
                Regex.IsMatch(shell, "AddMesMenuItem\\([^\\n]*\"" + step + "\"") ||
                shell.Contains("Name = \"" + step + "\"");                  // BOM item
            Assert.True(known, "Flow step has no matching menu item: " + step);
        }
    }

    [Fact]
    public void Flow_steps_are_unique_across_modules()
    {
        string catalog = Read("ModuleFlowCatalog.source.cs");
        var steps = Regex.Matches(catalog, "new FlowStage\\(\"(?<n>[A-Za-z0-9_]+)\"")
            .Cast<Match>().Select(m => m.Groups["n"].Value).ToList();
        var duplicate = steps.GroupBy(n => n, StringComparer.Ordinal).FirstOrDefault(g => g.Count() > 1);
        Assert.True(duplicate == null, duplicate == null ? "" : "Step appears in two flows: " + duplicate.Key);
    }

    [Fact]
    public void Flow_item_never_keeps_an_otherwise_empty_group_visible_and_has_no_title_guessed_permission()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.Contains("child.Visible && !IsFlowItem(child)", menu);

        int open = menu.IndexOf("private void OpenModuleFlow", StringComparison.Ordinal);
        Assert.True(open >= 0);
        string body = menu.Substring(open, 900);
        // OpenFromMenu guesses a permission from the title and would read "So do ... Linh kien" as component issue
        Assert.DoesNotContain("OpenFromMenu(", body);
    }

    [Fact]
    public void Quick_menu_search_is_enabled()
    {
        string shell = Read("Main_APP.source.cs");
        Assert.Contains("ShowFilterControl.Always", shell);
        Assert.Contains("ConfigureMenuAppearance();", shell);
    }
}
