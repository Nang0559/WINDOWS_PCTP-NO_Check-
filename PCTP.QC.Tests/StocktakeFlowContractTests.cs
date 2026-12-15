using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contracts for stocktake follow-ups: migration 207, freeze/schema guards in the form, and the read-only flow screens.</summary>
public sealed class StocktakeFlowContractTests
{
    private static string Read(string fileName)
    {
        string path = Path.Combine(AppContext.BaseDirectory, fileName);
        Assert.True(File.Exists(path), "Source contract file missing: " + path);
        return File.ReadAllText(path).Replace("\r\n", "\n");
    }

    [Fact]
    public void Migration207AddsPolicyFlagWithStrictDefaultAndKeepsReasonRequired()
    {
        string sql = Read("207_MES_StocktakeAddedLineRecountExempt.sql");
        Assert.DoesNotContain("\\n", sql);
        Assert.Contains("ADD ExemptAddedLines bit NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_ExemptAdded DEFAULT(0)", sql);
        Assert.Contains("WHEN l.IsUnexpected=1 AND p.ExemptAddedLines=1 THEN 0", sql);
        Assert.Contains("@ExemptAddedLines bit=NULL", sql);   // new parameter is last and optional: existing callers keep working
        // The exemption touches only the recount rule (Exceeds), never the reason rule (ReasonReq).
        string view = sql.Substring(sql.IndexOf("ALTER VIEW MES.vw_FVN_StocktakeLineControl", StringComparison.Ordinal));
        view = view.Substring(0, view.IndexOf("\nGO\n", StringComparison.Ordinal));
        string reasonReq = view.Substring(view.IndexOf("END AS Exceeds", StringComparison.Ordinal));
        Assert.DoesNotContain("ExemptAddedLines", reasonReq);
        Assert.False(Regex.IsMatch(sql, @"(?m)^\s*CREATE\s+OR\s+ALTER\b"), "SQL Server 2016 RTM: no CREATE OR ALTER statements.");
    }

    [Fact]
    public void Migration207RollbackRestoresDefinitionsBeforeDroppingColumn()
    {
        string rb = Read("207_ROLLBACK.sql");
        Assert.True(rb.IndexOf("ALTER VIEW MES.vw_FVN_StocktakeLineControl", StringComparison.Ordinal)
            < rb.IndexOf("DROP COLUMN ExemptAddedLines", StringComparison.Ordinal));
        string restoredView = rb.Substring(rb.IndexOf("ALTER VIEW", StringComparison.Ordinal));
        restoredView = restoredView.Substring(0, restoredView.IndexOf("\nGO\n", StringComparison.Ordinal));
        Assert.DoesNotContain("ExemptAddedLines", restoredView);
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='207'", rb);
    }

    [Fact]
    public void FormGuidesFreezeFirstWorkflowAndSchemaAndRelogin()
    {
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("DemandWarehouseFrozen", form);
        Assert.Contains("STOCKTAKE_FREEZE", form);
        Assert.Contains("IsSchemaReady", form);
        Assert.Contains("đăng nhập lại", form);
        string repo = Read("MesStocktakeRepository.source.cs");
        Assert.Contains("RequiredMigration = \"208\"", repo);
        Assert.Contains("RequiresFreeze", repo);
    }

    [Fact]
    public void ColoredRowsDoNotHideSelection()
    {
        string form = Read("FormMesStocktake.source.cs");
        string style = form.Substring(form.IndexOf("private void LineView_RowStyle", StringComparison.Ordinal));
        style = style.Substring(0, style.IndexOf("private string FrozenSummary", StringComparison.Ordinal));
        Assert.Contains("IsRowSelected(e.RowHandle)", style);
        Assert.Contains("Blend(", style);
    }

    [Fact]
    public void FlowScreensAreReadOnlyAndScopedLikeTheStocktakeScreen()
    {
        string service = Read("StocktakeFlowService.source.cs");
        Assert.Contains("Function = \"WAREHOUSE.STOCK_VIEW\"", service);
        Assert.Contains("HasDataScope(Function, \"AREA\"", service);
        Assert.Contains("ResolveScopeValues(Function, \"WAREHOUSE\"", service);
        Assert.Contains("CanSeeVariance", service);                       // blind count: variance only for reviewers
        Assert.False(Regex.IsMatch(service, @"\b(INSERT|UPDATE|DELETE|EXEC|MERGE)\b"), "Flow service must only SELECT.");
        foreach (string file in new[] { "FormMesStocktakeControlTower.source.cs", "FormMesStocktakeFlowConsole.source.cs" })
        {
            string ui = Read(file);
            Assert.DoesNotContain("MesStocktakeRepository", ui);          // no write path from the monitoring screens
            Assert.Contains("StocktakeFlowService.Function", ui);
        }
    }

    [Fact]
    public void FlowRepositoryStartsFromHeadersInsteadOfScanningTheWholeSummaryView()
    {
        string service = Read("StocktakeFlowService.source.cs");
        Assert.Contains("FROM MES.FVN_StocktakeHeader h", service);
        Assert.DoesNotContain("FROM MES.vw_FVN_StocktakeSummary", service);   // GROUP BY over all history: filters on IsFrozen cannot be pushed down
        Assert.Contains("h.Status IN ('COUNTING','REJECTED','SUBMITTED','APPROVED') OR fz.FreezeId IS NOT NULL", service);
    }

    [Fact]
    public void FlowMapDefinesAllNodesAndPillsDrivenByTheConsole()
    {
        string map = Read("MesStocktakeFlowMapControl.source.cs");
        string console = Read("FormMesStocktakeFlowConsole.source.cs");
        foreach (string node in new[] { "create", "freeze", "count", "submit", "approve", "post", "unfreeze", "audit" })
        {
            Assert.Contains("AddNode(\"" + node + "\"", map);
            // The console sets node state through a local helper `node("key", ...)` that calls SetNode(key, ...) (nodes are clickable and disabled without a selected stocktake).
            Assert.Contains("node(\"" + node + "\"", console);
        }
        foreach (string pill in new[] { "snap", "notFrozen", "frozen", "counting", "recount", "drift", "pending", "noReason", "rejected", "posted", "stillFrozen", "done" })
            Assert.Contains("AddPill(\"" + pill + "\"", map);
    }
}
