using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 180: ALLOW on an IFS Cross Reference row that PC-TP had BLOCKed re-opens the row (lifts the BLOCK, audited) instead of
/// throwing 59346. PC-TP overrides stay independent of IFS sync. SQL / UI are text checks (SQL is not executed).
/// </summary>
public sealed class SalesPartCrossRefAllowLiftsBlockContractTests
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
    public void Allow_on_an_ifs_row_lifts_the_pctp_block_and_audits_it()
    {
        string body = SetProcedureBody(Read("180_MesSalesPartCrossRefAllowLiftsBlock.source.sql"), "ALTER");
        Assert.Contains("OverrideAction = ''BLOCK''", body);
        Assert.Contains("DELETE MES.FVN_SalesPartCrossRefOverride", body);
        Assert.Contains("MES.FVN_SalesPartCrossRefOverrideAudit", body);
        Assert.Contains("''REMOVE''", body);
        // the lift happens before the "Sales Part usable" check and returns, so it never reaches the INSERT / UPDATE of an ALLOW row
        Assert.True(body.IndexOf("DELETE MES.FVN_SalesPartCrossRefOverride", StringComparison.Ordinal)
                    < body.IndexOf("59345", StringComparison.Ordinal));
        Assert.Contains("RETURN;", body);
    }

    [Fact]
    public void Allow_on_an_ifs_row_without_a_block_is_still_refused_and_the_other_rules_are_kept()
    {
        string body = SetProcedureBody(Read("180_MesSalesPartCrossRefAllowLiftsBlock.source.sql"), "ALTER");
        Assert.Contains("59346", body);
        Assert.DoesNotContain("59347", body);   // 179: 1 customer code can have several Sales Parts
        Assert.DoesNotContain("59355", body);
        foreach (string code in new[] { "59340", "59341", "59342", "59343", "59344", "59345", "59348" })
            Assert.Contains(code, body);
    }

    [Fact]
    public void Migration_180_changes_only_the_set_procedure_and_never_writes_ifs()
    {
        string sql = Read("180_MesSalesPartCrossRefAllowLiftsBlock.source.sql");
        Assert.DoesNotContain("DELETE IFS.", sql);
        Assert.DoesNotContain("UPDATE IFS.", sql);
        Assert.DoesNotContain("INSERT IFS.", sql);
        Assert.DoesNotContain("ALTER TABLE", sql);
        Assert.DoesNotContain("CREATE VIEW", sql);
        Assert.DoesNotContain("ALTER VIEW", sql);
        Assert.DoesNotContain("fn_FVN_StockPartCandidates", sql.Substring(sql.IndexOf("BEGIN TRY", StringComparison.Ordinal)));
        Assert.Contains("MigrationVersion = '179'", sql);
    }

    [Fact]
    public void Already_applied_guard_is_in_the_same_batch_as_the_work()
    {
        string sql = Read("180_MesSalesPartCrossRefAllowLiftsBlock.source.sql");
        int guard = sql.IndexOf("MigrationVersion = '180')", StringComparison.Ordinal);
        int work = sql.IndexOf("BEGIN TRY", StringComparison.Ordinal);
        Assert.True(guard > 0 && work > guard);
        Assert.DoesNotContain("\nGO", sql.Substring(guard, work - guard));
    }

    [Fact]
    public void Rollback_puts_the_179_procedure_back()
    {
        string rb = Read("180_ROLLBACK.source.sql");
        string body = SetProcedureBody(rb, "ALTER");
        Assert.Contains("59346", body);
        Assert.Contains("59355", body);
        Assert.DoesNotContain("Mo lai (ALLOW)", body);
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '180'", rb);
    }

    [Fact]
    public void Ifs_sync_still_never_touches_the_pctp_override_tables()
    {
        string sync = Read("097_IfsSalesPart.source.sql");
        Assert.DoesNotContain("FVN_SalesPartCrossRefOverride", sync);
        string service = Read("IfsSyncService.source.cs");
        Assert.DoesNotContain("FVN_SalesPartCrossRefOverride", service);
    }

    [Fact]
    public void Screen_tells_the_user_that_allow_reopens_a_blocked_row()
    {
        string form = Read("FormSalesPartManagement.source.cs");
        Assert.Contains("Đã mở lại mã khách", form);
        Assert.Contains("chọn ALLOW để mở lại", form);
    }
}
