using System;
using System.IO;
using PCTP.Shared.Common;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Hộp "Chọn mã hàng" của cấu hình FIFO phải tự lọc theo phạm vi quy tắc (Site / Area / Location), không nạp cả danh mục.
/// </summary>
public sealed class FifoPartScopeQueryTests
{
    [Fact]
    public void PartOnly_ScopesToSiteStock_WithoutAreaOrLocationJoin()
    {
        string sql = FifoPartScopeQuery.BuildSql(false, false);
        Assert.Contains("FROM dbo.FVN_SlotLot sl", sql);
        Assert.Contains("sl.SiteCode = @site", sql);
        Assert.Contains("sl.Quantity > 0", sql);
        Assert.DoesNotContain("FVN_InventoryAreaSlot", sql);
        Assert.DoesNotContain("FVN_SlotMesLocation", sql);
        Assert.DoesNotContain("@area", sql);
        Assert.DoesNotContain("@loc", sql);
    }

    [Fact]
    public void PartArea_JoinsTheAreaOfTheSlot_AsAParameter()
    {
        string sql = FifoPartScopeQuery.BuildSql(true, false);
        Assert.Contains("JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode = sl.SiteCode AND a.SlotId = sl.SlotId AND a.IsActive = 1 AND a.AreaCode = @area", sql);
        Assert.DoesNotContain("FVN_SlotMesLocation", sql);
    }

    [Fact]
    public void PartLocation_JoinsThePrimaryMesLocationOfTheSlot_AsAParameter()
    {
        string sql = FifoPartScopeQuery.BuildSql(false, true);
        Assert.Contains("JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode = sl.SiteCode AND sm.SlotId = sl.SlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1 AND sm.LocationNo = @loc", sql);
        Assert.DoesNotContain("FVN_InventoryAreaSlot", sql);
    }

    [Fact]
    public void AllCatalogPartsAreReturned_WithInScopeFlag_SoRulesCanBeSetBeforeStockExists()
    {
        string sql = FifoPartScopeQuery.BuildSql(true, false);
        Assert.Contains("FROM dbo.vFVN_PCTP_ItemCatalog c", sql);
        Assert.Contains("LEFT JOIN (", sql);
        Assert.Contains("AS InScope", sql);
        Assert.Contains("AS StockQty", sql);
        Assert.Contains("ORDER BY CASE WHEN s.ItemCode IS NULL THEN 1 ELSE 0 END, c.Code", sql);
    }

    [Fact]
    public void AreaAndLocationTogether_IsRejected()
    {
        Assert.Throws<ArgumentException>(() => FifoPartScopeQuery.BuildSql(true, true));
    }

    [Fact]
    public void SqlNeverEmbedsUserValues()
    {
        foreach (string sql in new[] { FifoPartScopeQuery.BuildSql(false, false), FifoPartScopeQuery.BuildSql(true, false), FifoPartScopeQuery.BuildSql(false, true) })
        {
            Assert.DoesNotContain("'PART'", sql);
            Assert.DoesNotContain("'WIP'", sql);
            Assert.DoesNotContain("'FG'", sql);
        }
    }

    [Theory]
    [InlineData(3, "PART", null, null, null)]                // Part: cả Site
    [InlineData(2, "wip", null, "WIP", null)]               // Part + Area
    [InlineData(1, "PART", "LOC-A1", null, "LOC-A1")]       // Part + Location
    [InlineData(4, "PART", "LOC-A1", null, null)]           // Location (không chọn mã)
    [InlineData(5, "FG", null, null, null)]                 // Area (không chọn mã)
    [InlineData(6, "FG", null, null, null)]                 // Site
    public void ScopeOf_OnlyConstrainsThePartAreaAndPartLocationLevels(int level, string area, string location, string expectArea, string expectLocation)
    {
        string a, l;
        FifoPartScopeQuery.ScopeOf(level, area, location, out a, out l);
        Assert.Equal(expectArea, a);
        Assert.Equal(expectLocation, l);
    }

    [Fact]
    public void PartLocation_WithoutALocation_ForcesTheUserToChooseFirst()
    {
        string a, l;
        Assert.Throws<ArgumentException>(() => FifoPartScopeQuery.ScopeOf(FifoPolicyRules.PartLocation, "PART", "  ", out a, out l));
        Assert.Throws<ArgumentException>(() => FifoPartScopeQuery.ScopeOf(FifoPolicyRules.PartArea, "XX", null, out a, out l));
    }

    [Fact]
    public void Describe_NamesTheScopeShownInThePickerTitle()
    {
        Assert.Equal("Site VN2W", FifoPartScopeQuery.Describe("VN2W", null, null));
        Assert.Equal("Area WIP", FifoPartScopeQuery.Describe("VN2W", "WIP", null));
        Assert.Equal("Location L1", FifoPartScopeQuery.Describe("VN2W", null, "L1"));
    }

    [Fact]
    public void Dialog_PicksPartsByTheSelectedScope_AndRepositoryIsScopeAware()
    {
        string form = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormItemFifoConfig.source.cs"));
        string repo = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FifoPolicyRepository.source.cs"));

        Assert.DoesNotContain("new FormChonMaHang(_repo.GetParts())", form);
        Assert.Contains("FifoPartScopeQuery.ScopeOf(Level", form);
        Assert.Contains("_repo.GetParts(areaFilter, locationFilter)", form);
        Assert.Contains("FifoPartScopeQuery.Describe(", form);
        Assert.Contains("_area.SelectedIndexChanged += (s, e) => ClearParts();", form);
        Assert.Contains("_location.EditValueChanged += (s, e) => ClearParts();", form);
        Assert.Contains("public DataTable GetParts(string areaCode, string locationNo)", repo);
        Assert.Contains("FifoPartScopeQuery.BuildSql(byArea, byLocation)", repo);
    }
}
