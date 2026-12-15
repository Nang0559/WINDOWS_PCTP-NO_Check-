using System;
using System.Data;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 177 (MES override layer for IFS Sales Part / Cross Reference), its repository / service / screen, and the delivery QR
/// resolver behaviour that the screen exists to fix. Text checks for SQL / UI (SQL is not executed here) plus real tests of the resolver.
/// </summary>
public sealed class SalesPartOverrideContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Migration_adds_override_layer_without_touching_the_ifs_mirrors()
    {
        string sql = Read("177_MesSalesPartCrossRefOverride.source.sql");
        Assert.DoesNotContain("DELETE IFS.", sql);
        Assert.DoesNotContain("UPDATE IFS.", sql);
        Assert.DoesNotContain("INSERT IFS.", sql);
        Assert.DoesNotContain("ALTER TABLE IFS.", sql);
        Assert.Contains("PRIMARY KEY (SiteCode, CatalogNo)", sql);
        Assert.Contains("PRIMARY KEY (SiteCode, CustomerNo, CatalogNo, CustomerPartNo)", sql);
        Assert.Contains("MES.FVN_SalesPartOverrideAudit", sql);
        Assert.Contains("MES.FVN_SalesPartCrossRefOverrideAudit", sql);
        Assert.Contains("MES.SALES_PART_OVERRIDE", sql);
    }

    [Fact]
    public void Already_applied_guard_is_in_the_same_batch_as_the_work()
    {
        string sql = Read("177_MesSalesPartCrossRefOverride.source.sql");
        int guard = sql.IndexOf("MigrationVersion = '177')", StringComparison.Ordinal);
        int work = sql.IndexOf("BEGIN TRY", StringComparison.Ordinal);
        Assert.True(guard > 0 && work > guard);
        // A GO between the guard's RETURN and BEGIN TRY would let the work run a second time.
        Assert.DoesNotContain("\nGO", sql.Substring(guard, work - guard));
    }

    [Fact]
    public void Delivery_gate_function_is_switched_to_the_runtime_views_and_verified()
    {
        string sql = Read("177_MesSalesPartCrossRefOverride.source.sql");
        Assert.Contains("MES.fn_FVN_StockPartCandidates", sql);
        Assert.Contains("MES.vw_FVN_SalesPartCrossReferenceRuntime AS xr", sql);
        Assert.Contains("MES.vw_FVN_SalesPartRuntime AS sp", sql);
        Assert.Contains("THROW 59354", sql);
        // Runtime views expose the columns the 106 / 120 function reads, with IsPresentInIfs constant 1.
        Match runtime = Regex.Match(sql, @"CREATE VIEW MES\.vw_FVN_SalesPartRuntime(?<body>.*?)WHERE e\.IsEffective = 1;'\);", RegexOptions.Singleline);
        Assert.True(runtime.Success);
        foreach (string column in new[] { "e.SiteCode", "e.CatalogNo", "e.InventoryPartNo", "e.ConvFactor", "e.InvertedConvFactor", "e.ActivePart", "e.SalesPartStatus" })
            Assert.Contains(column, runtime.Groups["body"].Value);
        Assert.Contains("CONVERT(bit, 1) AS IsPresentInIfs", runtime.Groups["body"].Value);
    }

    [Fact]
    public void Writes_are_validated_in_sql_and_audited_in_the_same_transaction()
    {
        string sql = Read("177_MesSalesPartCrossRefOverride.source.sql");
        foreach (string procedure in new[] { "usp_FVN_SalesPartOverride_Set", "usp_FVN_SalesPartOverride_Remove",
                     "usp_FVN_SalesPartCrossRefOverride_Set", "usp_FVN_SalesPartCrossRefOverride_Remove" })
            Assert.Contains("MES." + procedure, sql);
        Assert.Contains("A reason is required for a MES override.", sql);
        Assert.Contains("an ALLOW override is not needed", sql);
        Assert.Contains("there is nothing to block", sql);
    }

    [Fact]
    public void Service_requires_view_for_reads_and_create_for_writes_and_never_writes_ifs()
    {
        string cs = Read("SalesPartOverrideSetup.source.cs");
        Assert.Contains("\"MES.SALES_PART_OVERRIDE\"", cs);
        Assert.Contains("\"VIEW\", \"SITE\"", cs);
        Assert.Contains("\"CREATE\", \"SITE\"", cs);
        Assert.DoesNotContain("UPDATE IFS.", cs);
        Assert.DoesNotContain("INSERT IFS.", cs);
        Assert.DoesNotContain("DELETE IFS.", cs);
        Assert.Contains("Phải nhập lý do điều chỉnh.", cs);
    }

    [Fact]
    public void Screen_has_both_tabs_the_label_check_and_the_fk_warning()
    {
        string cs = Read("FormSalesPartManagement.source.cs");
        Assert.Contains("TabSalesPart", cs);
        Assert.Contains("TabCrossReference", cs);
        Assert.Contains("KIỂM TRA MÃ TEM", cs);
        Assert.Contains("FK_FVN_LUU_CrossRef", cs);
        Assert.Contains("SalesPartOverrideService.Function", cs);
    }

    // ---- The delivery QR error this screen exists to fix: label "28130KWW 7403" vs order line "28130-KWW-7403-HTVG".

    private static DataTable OrderLine()
    {
        var t = new DataTable();
        t.Columns.Add("DeliverySessionLineId", typeof(long));
        t.Columns.Add("FactoryPartNo", typeof(string));
        t.Columns.Add("PartNo", typeof(string));
        t.Columns.Add("CustomerPartNo", typeof(string));
        t.Columns.Add("CatalogNo", typeof(string));
        t.Columns.Add("RequiredQty", typeof(decimal));
        t.Rows.Add(1L, "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", 500m);
        return t;
    }

    [Fact]
    public void Label_code_without_the_line_suffix_is_refused_when_ifs_has_no_cross_reference_for_it()
    {
        long lineId;
        string error;
        bool ok = DeliverySessionLineResolver.TryPick(OrderLine(), "28130-KWW-7403-HTVG", "28130KWW 7403", 100m,
            out lineId, out error, (labelCode, factory) => false);
        Assert.False(ok);
        Assert.Contains("Mã khách trên tem [28130KWW7403] không khớp dòng đơn nào có mã FCC [28130-KWW-7403-HTVG]", error);
    }

    [Fact]
    public void Same_label_is_accepted_once_the_cross_reference_layer_maps_it_to_the_line_factory_part()
    {
        long lineId;
        string error;
        bool ok = DeliverySessionLineResolver.TryPick(OrderLine(), "28130-KWW-7403-HTVG", "28130KWW 7403", 100m,
            out lineId, out error, (labelCode, factory) =>
                DeliverySessionLineResolver.NormalizeCustomerCode(labelCode) == "28130KWW7403"
                && DeliverySessionLineResolver.NormalizeCustomerCode(factory) == "28130KWW7403HTVG");
        Assert.True(ok, error);
        Assert.Equal(1L, lineId);
    }
}
