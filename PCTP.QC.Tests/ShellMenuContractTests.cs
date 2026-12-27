using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-level guards for the main-app navigation: every item is created once, the component-ordering screen carries
/// the Excel upload action, and the former duplicate MES root groups stay gone.
/// </summary>
public sealed class ShellMenuContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Every_menu_item_name_is_created_exactly_once()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        var names = Regex.Matches(menu, "CreateMenuItem\\(\\s*\"(?<n>[A-Za-z0-9_]+)\"")
            .Cast<Match>().Select(m => m.Groups["n"].Value).ToList();
        Assert.NotEmpty(names);
        var duplicate = names.GroupBy(n => n, StringComparer.Ordinal).FirstOrDefault(g => g.Count() > 1);
        Assert.True(duplicate == null, duplicate == null ? "" : "Menu item created twice: " + duplicate.Key);
    }

    [Fact]
    public void Delivery_menu_has_one_profile_driven_customer_picker()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int group = menu.IndexOf("Name = \"menuGiaoKhach\"", StringComparison.Ordinal);
        int end = menu.IndexOf("_menuGiaoCauHinh = new", group, StringComparison.Ordinal);
        Assert.True(group >= 0 && end > group);
        string block = menu.Substring(group, end - group);
        Assert.Contains("menuDeliveryCustomerPicker", block);
        Assert.Contains("OpenGiaoHangCustomerPicker", block);
        Assert.DoesNotContain("menuGiaoKhach.Elements.Add(E_GHHVN_MP)", block);
        Assert.DoesNotContain("menuGiaoKhach.Elements.Add(E_GHHVN_SP)", block);
        Assert.DoesNotContain("menuGiaoKhach.Elements.Add(HTDelever)", block);
        Assert.Contains("[\"menuDeliveryCustomerPicker\"] = \"SHIPPING.DISPATCH\"", menu);
    }

    [Fact]
    public void Component_ordering_items_live_in_the_Linh_kien_group_in_flow_order()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int group = menu.IndexOf("Name = \"menuLinhKien\"", StringComparison.Ordinal);
        Assert.True(group >= 0);
        int end = menu.IndexOf("_menuSanXuat = new", group, StringComparison.Ordinal);
        string block = menu.Substring(group, end - group);
        int[] order = new[] { "menuPhieuDatHangLinhKienUi", "menuNhanLinhKien", "menuKhoLinhKien",
                "menuChungTuYeuCauLinhKien", "menuYeuCauXuatLinhKien" }
            .Select(n => block.IndexOf("\"" + n + "\"", StringComparison.Ordinal)).ToArray();
        Assert.All(order, i => Assert.True(i >= 0));
        Assert.Equal(order.OrderBy(i => i).ToArray(), order);
    }

    [Fact]
    public void Pack_spec_screen_has_its_own_menu_item_gated_by_the_component_po_function()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int group = menu.IndexOf("Name = \"menuIfsMap\"", StringComparison.Ordinal);
        int end = menu.IndexOf("_menuQuanTri = new", group, StringComparison.Ordinal);
        string block = menu.Substring(group, end - group);
        int customer = block.IndexOf("\"menuCustomerDeliveryProfiles\"", StringComparison.Ordinal);
        int spec = block.IndexOf("\"menuQuyCachDongGoi\"", StringComparison.Ordinal);
        int salesPart = block.IndexOf("\"menuSalesPartManagement\"", StringComparison.Ordinal);
        Assert.True(customer >= 0 && spec > customer && salesPart > spec,
            "Quy cách đóng gói thuộc nhóm master, sau cấu hình khách hàng và trước quản lý Sales Part.");

        Assert.Matches("\\[\"menuQuyCachDongGoi\"\\]\\s*=\\s*PCTP\\.Framework\\.UiLayout\\.UiLayoutModule\\.ComponentPoFunctionCode", menu);

        int open = menu.IndexOf("private void OpenQuyCachDongGoi", StringComparison.Ordinal);
        Assert.True(open >= 0);
        string body = menu.Substring(open, Math.Min(900, menu.Length - open));
        Assert.Contains("PCTP.Shared.Labels.FormFvnPackagingSpec(site)", body);
        Assert.Contains("ResolveDocumentSite(PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode)", body);

        // The title rule must come before the generic "linh kiện" rule, which would demand MES.COMPONENT_ISSUE.
        int map = menu.IndexOf("private static string ResolveFunctionCodeFromTitle", StringComparison.Ordinal);
        int titleRule = menu.IndexOf("\"Quy cách đóng gói\"", map, StringComparison.Ordinal);
        int generic = menu.IndexOf("\"MES.COMPONENT_ISSUE\"", map, StringComparison.Ordinal);
        Assert.True(titleRule > map && titleRule < generic);
    }

    [Fact]
    public void Component_po_screen_is_opened_with_the_upload_action()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int open = menu.IndexOf("private void OpenPhieuDatHangLinhKienUi", StringComparison.Ordinal);
        Assert.True(open >= 0);
        string body = menu.Substring(open, Math.Min(1400, menu.Length - open));
        Assert.Contains("ComponentPoUploadAction.Create()", body);
    }

    [Fact]
    public void Former_duplicate_MES_root_groups_are_gone_and_admin_items_have_their_own_group()
    {
        string main = Read("Main_APP.source.cs");
        Assert.DoesNotContain("menuMesExecutionGroup", main);
        Assert.DoesNotContain("menuMesBomGroup", main);
        Assert.DoesNotContain("accordionControl.Elements.Add(", main.Substring(main.IndexOf("private void AddMesBomNavigation", StringComparison.Ordinal)));

        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int admin = menu.IndexOf("Name = \"menuQuanTri\"", StringComparison.Ordinal);
        Assert.True(admin >= 0);
        string block = menu.Substring(admin, 1500);
        foreach (var n in new[] { "menuSecurityAdmin", "menuDocumentDesigner", "menuUiDataSourceDesigner", "menuUiMenuDesigner" })
            Assert.Contains("\"" + n + "\"", block);
    }
    [Fact]
    public void Menu_groups_follow_document_ownership_without_standalone_upload_or_report_roots()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int delivery = menu.IndexOf("accordionControlElement22.Elements.Add(_menuDonHangKhachHang)", StringComparison.Ordinal);
        int reports = menu.IndexOf("_menuKiemKe.Elements.Add(accordionControlElement28)", StringComparison.Ordinal);
        int receiving = menu.IndexOf("_menuNhapKhoQc.Elements.Add(NHAccordionControlElement)", StringComparison.Ordinal);
        int defects = menu.IndexOf("_menuNhapKhoQc.Elements.Add(E_Trahang)", StringComparison.Ordinal);
        Assert.True(delivery >= 0 && reports >= 0 && receiving >= 0 && defects > receiving);
        Assert.DoesNotContain("mainAccordionGroup.Elements.Add(_menuDonHangKhachHang)", menu);
        Assert.DoesNotContain("mainAccordionGroup.Elements.Add(accordionControlElement28)", menu);
        Assert.Contains("Text = \"Linh kiện PART\"", menu);
        Assert.Contains("Text = \"Sản xuất MES\"", menu);
        Assert.Contains("Text = \"Kho thành phẩm\"", menu);
        Assert.Contains("Text = \"Nhập kho & QC / Xử lý hàng lỗi\"", menu);
    }

    [Fact]
    public void Standalone_handling_unit_creation_is_not_exposed_and_history_is_scoped()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        Assert.DoesNotContain("CreateMenuItem(\"menuHandlingUnitPacking\"", menu);
        Assert.DoesNotContain("OpenHandlingUnitPacking", menu);
        Assert.Contains("menuHandlingUnitLabelHistoryComponent", menu);
        Assert.Contains("[\"menuHandlingUnitLabelHistoryComponent\"] = \"REPORT.TRACEABILITY\"", menu);
    }

}
