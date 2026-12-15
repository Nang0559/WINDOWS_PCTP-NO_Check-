using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 182: CK_MES_Plan_Status / CK_MES_Order_Status (migration 002) must allow every Status the 036 workflow writes.
/// 'FIRM' on a plan was rejected ("conflicted with the CHECK constraint CK_MES_Plan_Status"), 'PAUSED' on an order would be too.
/// SQL is not executed: these are text checks that tie the constraint lists to what 036 actually writes.
/// </summary>
public sealed class PlanOrderStatusCheckContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    private static IEnumerable<string> StatusesWrittenBy036(string sql, string updateMarker)
    {
        int start = sql.IndexOf(updateMarker, StringComparison.Ordinal);
        Assert.True(start >= 0, "036 update not found: " + updateMarker);
        int caseStart = sql.IndexOf("Status=CASE @ToStatus", start, StringComparison.Ordinal);
        int caseEnd = sql.IndexOf("ELSE Status END", caseStart, StringComparison.Ordinal);
        Assert.True(caseStart > start && caseEnd > caseStart);
        foreach (Match m in Regex.Matches(sql.Substring(caseStart, caseEnd - caseStart), "THEN ''([A-Z]+)''"))
            yield return m.Groups[1].Value;
    }

    private static string Section(string sql, string from, string to)
    {
        int a = sql.IndexOf(from, StringComparison.Ordinal);
        int b = sql.IndexOf(to, a + from.Length, StringComparison.Ordinal);
        Assert.True(a >= 0 && b > a, "section not found: " + from);
        return sql.Substring(a, b - a);
    }

    [Fact]
    public void Plan_constraint_allows_every_status_the_036_workflow_writes_including_firm()
    {
        string wf = Read("036_MesProductionLifecycleWorkflow.source.sql");
        string fix = Read("182_MesPlanOrderStatusCheckAllowFirmPaused.source.sql");
        string plan = Section(fix, "N'MES.FVN_ProductionPlan', N'CK_MES_Plan_Status'", "N'MES.FVN_ProductionOrder', N'CK_MES_Order_Status'");
        var written = new List<string>(StatusesWrittenBy036(wf, "UPDATE MES.FVN_ProductionPlan SET WorkflowStatusCode=@ToStatus"));
        Assert.Contains("FIRM", written);
        foreach (string status in written) Assert.Contains("''" + status + "''", plan);
        // the 002 values and the default stay allowed
        foreach (string old in new[] { "IMPORTED", "VALIDATED", "RELEASED", "CLOSED", "CANCELLED" }) Assert.Contains("''" + old + "''", plan);
    }

    [Fact]
    public void Order_constraint_allows_every_status_the_036_workflow_writes_including_paused()
    {
        string wf = Read("036_MesProductionLifecycleWorkflow.source.sql");
        string fix = Read("182_MesPlanOrderStatusCheckAllowFirmPaused.source.sql");
        string order = Section(fix, "N'MES.FVN_ProductionOrder', N'CK_MES_Order_Status'", "DECLARE @TableName");
        var written = new List<string>(StatusesWrittenBy036(wf, "UPDATE MES.FVN_ProductionOrder SET WorkflowStatusCode=@ToStatus"));
        Assert.Contains("PAUSED", written);
        foreach (string status in written) Assert.Contains("''" + status + "''", order);
        foreach (string old in new[] { "CREATED", "RELEASED", "RUNNING", "COMPLETED", "CLOSED", "CANCELLED" }) Assert.Contains("''" + old + "''", order);
    }

    [Fact]
    public void Migration_182_only_widens_the_two_constraints_keeps_them_trusted_and_changes_no_data()
    {
        string sql = Read("182_MesPlanOrderStatusCheckAllowFirmPaused.source.sql");
        Assert.Contains("WITH CHECK ADD CONSTRAINT", sql);
        Assert.DoesNotContain("WITH NOCHECK", sql);
        Assert.Contains("is_not_trusted = 0", sql);
        Assert.DoesNotContain("UPDATE MES.", sql);
        Assert.DoesNotContain("DELETE MES.", sql);
        Assert.DoesNotContain("DROP TABLE", sql);
        // idempotent and not gated by the registry of a previous migration
        Assert.Contains("IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '182')", sql);
        Assert.DoesNotContain("MigrationVersion = '036'", sql);
    }

    [Fact]
    public void Rollback_182_refuses_while_firm_plans_or_paused_orders_exist()
    {
        string sql = Read("182_ROLLBACK.source.sql");
        Assert.Contains("Status = 'FIRM'", sql);
        Assert.Contains("Status = 'PAUSED'", sql);
        Assert.Contains("THROW 54011", sql);
        Assert.Contains("THROW 54012", sql);
    }
}
