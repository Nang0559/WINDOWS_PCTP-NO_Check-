using System;
using System.Data;
using System.IO;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 179: one customer code can map to several Sales Parts in PC-TP (IFS allows only one), the override survives IFS sync,
/// and the delivery resolver accepts the same customer code for each of those Sales Parts. SQL / UI are text checks (SQL is not executed).
/// </summary>
public sealed class SalesPartOneCustomerCodeManyCatalogContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    private static string SetProcedureBody(string sql, string createOrAlter)
    {
        int start = sql.IndexOf(createOrAlter + " PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Set", StringComparison.Ordinal);
        Assert.True(start >= 0, "procedure block not found");
        int end = sql.IndexOf("END;');", start, StringComparison.Ordinal);
        Assert.True(end > start);
        return sql.Substring(start, end - start);
    }

    [Fact]
    public void Migration_179_removes_the_one_code_one_sales_part_rule_but_keeps_the_other_validations()
    {
        string body = SetProcedureBody(Read("179_MesSalesPartOneCustomerCodeManyCatalog.source.sql"), "ALTER");
        Assert.DoesNotContain("59347", body);
        Assert.Contains("59355", body);                 // only refuses an ALLOW that IFS already gives
        foreach (string code in new[] { "59340", "59341", "59342", "59343", "59344", "59345", "59346", "59348" })
            Assert.Contains(code, body);
        Assert.Contains("MES.FVN_SalesPartCrossRefOverrideAudit", body);   // still audited in the same transaction
    }

    [Fact]
    public void Migration_179_never_writes_ifs_and_leaves_the_delivery_gate_views_alone()
    {
        string sql = Read("179_MesSalesPartOneCustomerCodeManyCatalog.source.sql");
        Assert.DoesNotContain("DELETE IFS.", sql);
        Assert.DoesNotContain("UPDATE IFS.", sql);
        Assert.DoesNotContain("INSERT IFS.", sql);
        Assert.DoesNotContain("ALTER TABLE IFS.", sql);
        Assert.DoesNotContain("ALTER VIEW MES.vw_FVN_SalesPartCrossReferenceEffective", sql);
        Assert.DoesNotContain("CREATE VIEW MES.vw_FVN_SalesPartCrossReferenceEffective", sql);
        Assert.DoesNotContain("MES.vw_FVN_SalesPartCrossReferenceRuntime", sql.Substring(sql.IndexOf("BEGIN TRY", StringComparison.Ordinal)));
        Assert.Contains("CREATE VIEW MES.vw_FVN_SalesPartCrossReferenceAdmin", sql);
        Assert.Contains("CatalogCountForKey", sql);
        Assert.Contains("MigrationVersion = '177'", sql);
    }

    [Fact]
    public void Already_applied_guard_is_in_the_same_batch_as_the_work()
    {
        string sql = Read("179_MesSalesPartOneCustomerCodeManyCatalog.source.sql");
        int guard = sql.IndexOf("MigrationVersion = '179')", StringComparison.Ordinal);
        int work = sql.IndexOf("BEGIN TRY", StringComparison.Ordinal);
        Assert.True(guard > 0 && work > guard);
        Assert.DoesNotContain("\nGO", sql.Substring(guard, work - guard));
    }

    [Fact]
    public void Rollback_restores_the_177_rule_and_drops_only_the_admin_view()
    {
        string rb = Read("179_ROLLBACK.source.sql");
        Assert.Contains("DROP VIEW MES.vw_FVN_SalesPartCrossReferenceAdmin", rb);
        Assert.Contains("THROW 59347", SetProcedureBody(rb, "ALTER"));
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '179'", rb);
    }

    [Fact]
    public void Ifs_sync_only_merges_the_ifs_mirrors_and_never_touches_the_override_tables()
    {
        string sync = Read("097_IfsSalesPart.source.sql");
        Assert.Contains("MERGE IFS.FVN_SalesPartCrossReference", sync);
        Assert.DoesNotContain("FVN_SalesPartCrossRefOverride", sync);
        Assert.DoesNotContain("FVN_SalesPartOverride", sync);
        string service = Read("IfsSyncService.source.cs");
        Assert.DoesNotContain("FVN_SalesPartCrossRefOverride", service);
        Assert.DoesNotContain("FVN_SalesPartOverride", service);
    }

    [Fact]
    public void Screen_reads_the_admin_view_numbers_rows_and_shows_the_catalog_count()
    {
        string repo = Read("SalesPartOverrideSetup.source.cs");
        Assert.Contains("MES.vw_FVN_SalesPartCrossReferenceAdmin", repo);
        Assert.Contains("e.CatalogCountForKey", repo);
        string form = Read("FormSalesPartManagement.source.cs");
        Assert.Contains("CustomDrawRowIndicator", form);
        Assert.Contains("CatalogCountForKey", form);
    }

    // ---- Customer 100001: customer code 28130-KWW-7403 -> Sales Parts 28130-KWW-7403 (IFS) and 28130-KWW-7403-HTVG (PC-TP ALLOW).

    private static DataTable OrderWithBothSalesParts()
    {
        var t = new DataTable();
        t.Columns.Add("DeliverySessionLineId", typeof(long));
        t.Columns.Add("FactoryPartNo", typeof(string));
        t.Columns.Add("PartNo", typeof(string));
        t.Columns.Add("CustomerPartNo", typeof(string));
        t.Columns.Add("CatalogNo", typeof(string));
        t.Columns.Add("RequiredQty", typeof(decimal));
        t.Rows.Add(1L, "28130-KWW-7403", "28130-KWW-7403", "28130-KWW-7403", "28130-KWW-7403", 500m);
        t.Rows.Add(2L, "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", "28130-KWW-7403-HTVG", 500m);
        return t;
    }

    // What MES.fn_FVN_DeliveryPartCheck returns after the override: the label code maps to BOTH factory parts.
    private static bool BothSalesPartsMapped(string labelCode, string factory)
    {
        return DeliverySessionLineResolver.NormalizeCustomerCode(labelCode) == "28130KWW7403"
            && (DeliverySessionLineResolver.NormalizeCustomerCode(factory) == "28130KWW7403"
                || DeliverySessionLineResolver.NormalizeCustomerCode(factory) == "28130KWW7403HTVG");
    }

    [Theory]
    [InlineData("28130-KWW-7403", 1L)]
    [InlineData("28130-KWW-7403-HTVG", 2L)]
    public void One_customer_label_resolves_to_the_line_of_whichever_sales_part_the_fcc_label_names(string fccPart, long expectedLine)
    {
        long lineId;
        string error;
        bool ok = DeliverySessionLineResolver.TryPick(OrderWithBothSalesParts(), fccPart, "28130-KWW-7403", 100m,
            out lineId, out error, BothSalesPartsMapped);
        Assert.True(ok, error);
        Assert.Equal(expectedLine, lineId);
    }

    [Fact]
    public void Without_the_override_the_same_label_is_refused_for_the_second_sales_part()
    {
        long lineId;
        string error;
        bool ok = DeliverySessionLineResolver.TryPick(OrderWithBothSalesParts(), "28130-KWW-7403-HTVG", "28130-KWW-7403", 100m,
            out lineId, out error, (label, factory) => DeliverySessionLineResolver.NormalizeCustomerCode(factory) == "28130KWW7403");
        Assert.False(ok);
        Assert.Contains("không khớp dòng đơn nào có mã FCC [28130-KWW-7403-HTVG]", error);
    }
}
