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
    public void PartOnly_ListsEveryPartOfTheSite()
    {
        string sql = FifoPartScopeQuery.BuildSql(false, false);
        Assert.Contains("CAST(1 AS bit) AS InScope", sql);
        Assert.Contains("c.SiteCode = @site", sql);
        Assert.Contains("FROM MES.FVN_InventoryBalance b", sql);
        Assert.DoesNotContain("FVN_SlotLot", sql);
        Assert.DoesNotContain("@area", sql);
        Assert.DoesNotContain("@loc", sql);
        Assert.Null(FifoPartScopeQuery.FilterCaption(null, null));
    }

    [Fact]
    public void PartArea_MembershipComesFromAccountingGroup_NotFromStock()
    {
        string sql = FifoPartScopeQuery.BuildSql(true, false);
        Assert.Contains("FROM MES.vw_FVN_ComponentPartClassification v", sql);
        Assert.Contains("v.EffectiveSourceAreaCode = @area AND v.Reason <> 'GROUP_NOT_CONFIGURED'", sql);
        Assert.Contains("CASE WHEN m.PartNo IS NULL THEN 0 ELSE 1 END AS bit) AS InScope", sql);
        Assert.DoesNotContain("@loc", sql);
    }

    [Fact]
    public void PartLocation_ListsOnlyPartsStockedInThatLocation()
    {
        string sql = FifoPartScopeQuery.BuildSql(false, true);
        Assert.Contains("b.LocationNo = @loc", sql);
        Assert.Contains("CASE WHEN s.PartNo IS NULL THEN 0 ELSE 1 END AS bit) AS InScope", sql);
        Assert.DoesNotContain("vw_FVN_ComponentPartClassification", sql);
        Assert.DoesNotContain("@area", sql);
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
