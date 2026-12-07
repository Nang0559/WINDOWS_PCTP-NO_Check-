using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contracts for migration 208 (stocktake review fixes) and the code that depends on it.</summary>
public sealed class StocktakeReviewContractTests
{
    private static string Read(string fileName)
    {
        string path = Path.Combine(AppContext.BaseDirectory, fileName);
        Assert.True(File.Exists(path), "Source contract file missing: " + path);
        return File.ReadAllText(path).Replace("\r\n", "\n");
    }

    private static string Proc(string sql, string name)
    {
        int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_" + name, StringComparison.Ordinal);
        Assert.True(start >= 0, "Procedure not found: " + name);
        return sql.Substring(start, sql.IndexOf("\nGO\n", start, StringComparison.Ordinal) - start);
    }

    [Theory]
    [InlineData("ApproveAndPost", "Status='POSTED'")]
    [InlineData("Cancel", "Status='CANCELLED'")]
    public void PostAndCancelReleaseTheFreezeInTheSameTransaction(string proc, string statusChange)
    {
        string body = Proc(Read("208_MES_StocktakeReviewFixes.sql"), proc);
        int status = body.IndexOf(statusChange, StringComparison.Ordinal);
        int release = body.IndexOf("UPDATE MES.FVN_StocktakeFreeze SET UnfrozenAtUtc=SYSUTCDATETIME()", StringComparison.Ordinal);
        int commit = body.LastIndexOf("COMMIT TRANSACTION", StringComparison.Ordinal);
        Assert.True(status >= 0 && release > status && commit > release, "Freeze must be released after the status change and before COMMIT.");
        Assert.Contains("'UNFROZEN'", body);
    }

    [Fact]
    public void ActorCodeIsTrimmedBeforeAnyFourEyesComparison()
    {
        string sql = Read("208_MES_StocktakeReviewFixes.sql");
        foreach (string name in new[] { "ApproveAndPost", "Cancel", "Reject", "Reopen", "Create", "Rebase", "AddLine" })
        {
            string body = Proc(sql, name);
            int trim = body.IndexOf("SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')))", StringComparison.Ordinal);
            int firstUse = body.IndexOf("DemandAccessById", StringComparison.Ordinal);
            Assert.True(trim >= 0, name + " must trim @ActorCode.");
            if (firstUse >= 0) Assert.True(trim < firstUse, name + " must trim before the permission check.");
        }
    }

    [Fact]
    public void CancelOfASubmittedStocktakeNeedsApprove()
    {
        string body = Proc(Read("208_MES_StocktakeReviewFixes.sql"), "Cancel");
        Assert.Matches(new Regex(@"IF @Status='SUBMITTED'\s+EXEC MES\.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE\.STOCK_ADJUST','APPROVE'"), body);
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("submitted ? \"APPROVE\" : \"EDIT\"", form);
    }

    [Fact]
    public void SqlListLinesHidesSystemQuantitiesUnlessTheActorMayReviewAndAsked()
    {
        string sql = Read("208_MES_StocktakeReviewFixes.sql");
        string body = sql.Substring(sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_ListLines", StringComparison.Ordinal));
        body = body.Substring(0, body.IndexOf("\nGO\n", StringComparison.Ordinal));
        Assert.Contains("@IncludeSystemQty=1", body);
        Assert.Contains("'WAREHOUSE.STOCK_ADJUST','APPROVE'", body);
        foreach (string column in new[] { "ExpectedQty", "VarianceQty", "CurrentOnHandQty", "VariancePct" })
            Assert.Matches(new Regex(@"CASE WHEN @Reveal=1 THEN [^\n]*END AS " + column), body);
        string repo = Read("MesStocktakeRepository.source.cs");
        Assert.Contains("MES.usp_FVN_Stocktake_ListLines", repo);
        Assert.DoesNotContain("l.ExpectedQty,l.ReservedQty", repo);   // no raw table select of expected quantities from the client
        Assert.Contains("RequiredMigration = \"208\"", repo);
    }

    [Fact]
    public void RecountThresholdsAreBothStrictlyGreaterThan()
    {
        string sql = Read("208_MES_StocktakeReviewFixes.sql");
        string view = sql.Substring(sql.IndexOf("ALTER VIEW MES.vw_FVN_StocktakeLineControl", StringComparison.Ordinal));
        view = view.Substring(0, view.IndexOf("\nGO\n", StringComparison.Ordinal));
        Assert.Contains("ABS(l.VarianceQty)*100>p.RecountThresholdPct*l.ExpectedQty", view);
        Assert.Contains("ABS(l.VarianceQty)>p.RecountThresholdQty", view);
        Assert.DoesNotContain(">=p.RecountThresholdQty", view);
        Assert.Contains("p.ExemptAddedLines=1", view);   // 207 behaviour kept
    }

    [Fact]
    public void LegacyFrozenButPostedOrCancelledStocktakesAreReleasedByTheMigration()
    {
        string sql = Read("208_MES_StocktakeReviewFixes.sql");
        Assert.Contains("h.Status IN('POSTED','CANCELLED')", sql);
        Assert.Contains("UnfrozenBy=N'MIGRATION 208'", sql);
        Assert.False(Regex.IsMatch(sql, @"(?m)^\s*CREATE\s+OR\s+ALTER\b"), "SQL Server 2016 RTM: no CREATE OR ALTER statements.");
        foreach (string table in new[] { "UserAccount", "UserRole", "Role", "RoleFunctionPermission", "RoleDataScope", "UserDataScope", "UserFunctionOverride", "FunctionCatalog", "ActionCatalog" })
            Assert.Contains("OBJECT_ID(N'SEC." + table + "',N'U') IS NULL", sql);
    }

    [Fact]
    public void RollbackRestoresPreviousDefinitionsAndDropsTheNewProcedure()
    {
        string rb = Read("208_ROLLBACK.sql");
        Assert.Contains("DROP PROCEDURE MES.usp_FVN_Stocktake_ListLines", rb);
        Assert.Contains(">=p.RecountThresholdQty", rb);   // 207 definition restored
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='208'", rb);
        Assert.DoesNotContain("UnfrozenBy=@ActorCode,UnfreezeReason=N'Tự mở kho sau ghi sổ", rb);
    }
}
