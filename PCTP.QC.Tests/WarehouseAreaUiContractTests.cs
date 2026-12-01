using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// SITE → AREA → WAREHOUSE → RACK → SLOT trên giao diện: menu "Khu vực (Area)", chọn khu vực khi đăng ký Rack,
/// và Kho chưa gán khu vực không được để Rack mới "biến mất" khỏi bản đồ.
/// </summary>
public sealed class WarehouseAreaUiContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Menu_HasAnAreaEntry_InTheMasterSetupGroup_WithTheWarehouseMapPermission()
    {
        string menu = Read("src/Main_APP.Menu.cs");
        Assert.Contains("_menuIfsMap.Elements.Add(CreateMenuItem(\"menuWarehouseAreaSetup\"", menu);
        Assert.Contains("[\"menuWarehouseAreaSetup\"] = \"WAREHOUSE.WAREHOUSE_IFS_MAP\"", menu);
        Assert.Contains("new PCTP.Modules.IfsSync.FormWarehouseAreaSetup(site)", menu);
        Assert.Contains("ResolveDocumentSite(\"WAREHOUSE.WAREHOUSE_IFS_MAP\")", menu);
    }

    [Fact]
    public void AreaSetupForm_ListsAreasAndAssignsWarehousesThroughTheScopedRepository()
    {
        string form = Read("FormWarehouseAreaSetup.source.cs");
        Assert.Contains("_repository.GetWarehouseMap(_site)", form);
        Assert.Contains("_repository.SetWarehouseArea(_site,", form);
        Assert.Contains("BulkImportConfig.IsBulkWarehouse(name)", form);                        // kho ảo A0 không gán ở đây
        Assert.Contains("WarehouseAreaCodes.Part", form);
        Assert.Contains("WarehouseAreaCodes.Wip", form);
        Assert.Contains("WarehouseAreaCodes.Fg", form);
        Assert.DoesNotContain("SqlCommand", form);                                              // không truy cập DB trực tiếp từ form
    }

    [Fact]
    public void RegisterRack_ChoosesAnArea_FiltersWarehouses_AndNeverLeavesTheWarehouseWithoutOne()
    {
        string form = Read("FormRegisterRack.source.cs");
        Assert.Contains("BuildAreaSelector();", form);
        Assert.Contains("\"AreaCode IS NULL OR AreaCode = '\"", form);
        // area is required, and must agree with the warehouse's own area
        Assert.Contains("Vui lòng chọn khu vực (PART / WIP / FG) cho Rack!", form);
        Assert.Contains("Warehouse này thuộc khu vực", form);
        // an unassigned warehouse is assigned (after confirmation) BEFORE the dialog returns OK
        int assign = form.IndexOf("_assignArea(WarehouseId, area);", StringComparison.Ordinal);
        int ok = form.IndexOf("this.DialogResult = DialogResult.OK;", StringComparison.Ordinal);
        Assert.True(assign > 0 && ok > assign);
        Assert.Contains("SetWarehouseArea(AppSettingsSiteContext.Default.SiteCode, id, area)", form);
        Assert.Contains("public string AreaCode", form);
    }

    [Fact]
    public void RegisterRack_KeepsEveryControlInsideTheFormAfterTheAreaRowWasInserted()
    {
        string d = Read("FormRegisterRack.Designer.source.cs");
        int height = int.Parse(Regex.Match(d, @"this\.ClientSize = new System\.Drawing\.Size\(\d+, (\d+)\)").Groups[1].Value);
        Assert.True(height >= 376);
        foreach (Match m in Regex.Matches(d, @"this\.(\w+)\.Location = new System\.Drawing\.Point\((\d+), (\d+)\)"))
        {
            string name = m.Groups[1].Value; int y = int.Parse(m.Groups[3].Value);
            Assert.True(name == "labelControl3" || y >= 102, name + " would overlap the Area row at y=66..91 (y=" + y + ").");
            Assert.True(y + 22 <= height, name + " falls outside the form.");
        }
    }

    [Fact]
    public void WarehouseOptions_CarryTheArea_AndTheMapPassesTheCurrentArea()
    {
        string repo = Read("WarehouseRepository.source.cs");
        Assert.Matches(@"SELECT w\.WarehouseId, w\.Name, w\.IfsWarehouseCode, w\.IfsLocationNo, w\.AreaCode, a\.AreaName", repo);
        Assert.Contains("LEFT JOIN dbo.FVN_Area a ON a.SiteCode = w.SiteCode AND a.AreaCode = w.AreaCode", repo);
        Assert.Contains("new FormRegisterRack(_warehouseService, _selectedAreaCode)", Read("MainStockSV.Navigation.source.cs"));
    }
}
