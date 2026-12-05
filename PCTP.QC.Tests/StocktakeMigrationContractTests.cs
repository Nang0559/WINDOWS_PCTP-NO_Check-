using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contracts for MES stocktake migrations 204/205 and the stocktake UI (no SQL Server required).</summary>
public sealed class StocktakeMigrationContractTests
{
    private static string Read(string fileName)
    {
        string path = Path.Combine(AppContext.BaseDirectory, fileName);
        Assert.True(File.Exists(path), "Stocktake source contract file missing: " + path);
        return File.ReadAllText(path);
    }

    [Theory]
    [InlineData("204_MES_StocktakePartWipFg.sql")]
    [InlineData("205_MES_StocktakeHardening.sql")]
    public void MigrationHasNoLiteralBackslashNEscapes(string file)
    {
        Assert.DoesNotContain("\\n", Read(file));
    }

    [Theory]
    [InlineData("204_MES_StocktakePartWipFg.sql")]
    [InlineData("205_MES_StocktakeHardening.sql")]
    public void ExecArgumentsAreNotExpressions(string file)
    {
        // T-SQL rejects CASE (and other expressions) as EXEC arguments: Msg 156.
        Assert.False(Regex.IsMatch(Read(file),
            @"^\s*@(FromSlotId|ToSlotId|FromStockState|ToStockState)\s*=\s*CASE", RegexOptions.IgnoreCase | RegexOptions.Multiline));
    }

    [Fact]
    public void PostingCallAssignsIdempotencyKeyBeforeExec()
    {
        string sql = Read("204_MES_StocktakePartWipFg.sql");
        int assign = sql.IndexOf("SET @Idem=", StringComparison.Ordinal);
        int exec = sql.IndexOf("EXEC dbo.usp_FVN_PCTP_PostStockMovement", StringComparison.Ordinal);
        Assert.True(assign > 0 && assign < exec, "@Idem must be assigned before posting.");
    }

    [Fact]
    public void HardeningMigrationGuardsSnapshotDriftAndFourEyes()
    {
        string sql = Read("205_MES_StocktakeHardening.sql");
        Assert.Contains("vw_FVN_StocktakeLineDrift", sql);
        Assert.Contains("THROW 58457", sql);          // approve refuses on drift
        Assert.Contains("THROW 58432", sql);          // submit refuses on drift
        Assert.Contains("usp_FVN_Stocktake_Rebase", sql);
        Assert.Contains("usp_FVN_Stocktake_AddLine", sql);
        Assert.Contains("IsUnexpected", sql);
        Assert.Contains("LINE_ADDED", sql);
        Assert.Contains("CreatedBy=@ActorCode OR SubmittedBy=@ActorCode", sql);
        Assert.Contains("EventType IN('COUNTED','LINE_ADDED')", sql);
        Assert.Contains("MigrationVersion='205'", sql);
    }

    [Fact]
    public void StocktakeFormChecksWarehouseScopeAndExposesNewActions()
    {
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("DemandStocktakeScope(\"EDIT\")", form);
        Assert.Contains("DemandStocktakeScope(\"APPROVE\")", form);
        Assert.Contains("\"WAREHOUSE\"", form);
        Assert.Contains("_repository.Reopen(", form);
        Assert.Contains("_repository.Rebase(", form);
        Assert.Contains("_repository.AddLine(", form);
        Assert.Contains("ExportToXlsx", form);
        Assert.Contains("LineView_RowStyle", form);
    }

    [Fact]
    public void RepositoryUsesOnlyStoredProceduresForMutations()
    {
        string repo = Read("MesStocktakeRepository.source.cs");
        Assert.Contains("MES.usp_FVN_Stocktake_Rebase", repo);
        Assert.Contains("MES.usp_FVN_Stocktake_AddLine", repo);
        Assert.DoesNotContain("UPDATE MES.FVN_StocktakeLine", repo);
        Assert.DoesNotContain("INSERT MES.FVN_StocktakeLine", repo);
    }
}
