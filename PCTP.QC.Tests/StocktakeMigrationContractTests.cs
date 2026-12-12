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
        return File.ReadAllText(path).Replace("\r\n", "\n");   // checkout may be CRLF on Windows
    }

    [Theory]
    [InlineData("204_MES_StocktakePartWipFg.sql")]
    [InlineData("205_MES_StocktakeHardening.sql")]
    [InlineData("206_MES_StocktakeControls.sql")]
    public void MigrationHasNoLiteralBackslashNEscapes(string file)
    {
        Assert.DoesNotContain("\\n", Read(file));
    }

    [Theory]
    [InlineData("204_MES_StocktakePartWipFg.sql")]
    [InlineData("205_MES_StocktakeHardening.sql")]
    [InlineData("206_MES_StocktakeControls.sql")]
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
    public void StocktakeFormCountsBlindUnlessUserCanApprove()
    {
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("_blind.Checked = true", form);
        Assert.Contains("CanReviewVariance()", form);
        Assert.Contains("\"WAREHOUSE.STOCK_ADJUST\", \"APPROVE\", \"AREA\"", form);
        Assert.Contains("BlindLineColumns", form);
        Assert.Contains("\"ExpectedQty\"", form);
        Assert.Contains("\"VarianceQty\"", form);
        // Variance-only filter must never be usable while counting blind.
        Assert.Contains("_varianceOnly.Checked && !IsBlind", form);
        // Row colours must not reveal variance / reserve shortfall to a blind counter.
        Assert.Contains("!IsBlind && counted", form);
    }

    [Fact]
    public void ScanDoesNotPickFirstRowThatMatchesOnlyOneToken()
    {
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("TokenMatches(tokens, row[\"LotNo\"])", form);
        Assert.Contains("if (!lot && !part)", form);
        Assert.Contains("best.Count > 1", form);
        // The old behaviour (any of LotNo / PartNo / LocationNo token selects the first row) must not come back.
        Assert.DoesNotContain("string partNo = Convert.ToString(row[\"PartNo\"]);", form);
    }

    [Fact]
    public void CountingKeepsPositionAndDoesNotReuseThePreviousQuantity()
    {
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("private void ReloadLines()", form);
        Assert.Contains("TopRowIndex", form);
        Assert.Contains("_countedQty.EditValue = null", form);
        Assert.Contains("Nhập SL thực đếm", form);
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

    [Fact]
    public void ControlsMigrationFreezesTheLedgerAndHoldsTheFreezeWhilePosting()
    {
        string sql = Read("206_MES_StocktakeControls.sql");
        Assert.Contains("TR_FVN_InventoryTransaction_StocktakeFreeze ON MES.FVN_InventoryTransaction AFTER INSERT", sql);
        Assert.Contains("THROW 58500", sql);
        // Only the stocktake's own adjustments pass, and only while it is APPROVED (inside ApproveAndPost's transaction).
        Assert.Contains("h.Status=''APPROVED''", sql);
        // Approve locks the freeze row before the drift check and the posting.
        string approve = sql.Substring(sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost", StringComparison.Ordinal));
        int lockCall = approve.IndexOf("usp_FVN_Stocktake_RequireFreeze @StocktakeId,1", StringComparison.Ordinal);
        int drift = approve.IndexOf("vw_FVN_StocktakeLineDrift", StringComparison.Ordinal);
        int post = approve.IndexOf("EXEC dbo.usp_FVN_PCTP_PostStockMovement", StringComparison.Ordinal);
        Assert.True(lockCall > 0 && lockCall < drift && drift < post, "freeze lock must precede drift check and posting");
        Assert.Contains("MigrationVersion='206'", sql);
    }

    [Fact]
    public void EveryStocktakeProcedureChecksPermissionInSql()
    {
        string sql = Read("206_MES_StocktakeControls.sql");
        foreach (string proc in new[] { "Create", "SetCount", "Submit", "Reject", "Reopen", "Rebase", "AddLine", "ApproveAndPost", "Cancel",
                                         "Freeze", "Unfreeze", "ImportCounts", "ConfirmMatch", "SetVarianceReason", "SetPolicy" })
        {
            int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_" + proc + "\n", StringComparison.Ordinal);
            if (start < 0) start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_" + proc + " ", StringComparison.Ordinal);
            Assert.True(start >= 0, proc + " missing");
            int end = sql.IndexOf("\nGO\n", start, StringComparison.Ordinal);
            string body = sql.Substring(start, end - start);
            Assert.Contains("usp_FVN_Stocktake_DemandAccess", body);
        }
        // Submit and Cancel keep EDIT; the unused CANCEL / CONFIRM actions are NOT switched on for them.
        foreach (string proc in new[] { "Submit", "Cancel" })
        {
            int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_" + proc, StringComparison.Ordinal);
            string body = sql.Substring(start, sql.IndexOf("\nGO\n", start, StringComparison.Ordinal) - start);
            Assert.Contains("'WAREHOUSE.STOCK_ADJUST','EDIT'", body);
        }
        Assert.Contains("'WAREHOUSE.STOCKTAKE_FREEZE'", sql);
        Assert.Contains("'WAREHOUSE.STOCKTAKE_UPLOAD'", sql);
    }

    [Fact]
    public void VariancePolicyForcesRecountAndReasonAtApprovalNotAtBlindCount()
    {
        string sql = Read("206_MES_StocktakeControls.sql");
        Assert.Contains("MES.FVN_StocktakePolicy", sql);
        Assert.Contains("THROW 58510", sql);   // outstanding recount blocks submit / approve
        Assert.Contains("THROW 58520", sql);   // missing reason blocks approve
        Assert.Contains("THROW 58511", sql);   // recount by a different person
        string setCount = sql.Substring(sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Stocktake_SetCount", StringComparison.Ordinal));
        setCount = setCount.Substring(0, setCount.IndexOf("\nGO\n", StringComparison.Ordinal));
        Assert.DoesNotContain("ReasonMissing", setCount);   // counter is never asked for a reason: they must not know which lines differ
        Assert.Contains("usp_FVN_Stocktake_SetVarianceReason", sql);
        // Confirmers and importers count as counters for four-eyes.
        Assert.Contains("EventType IN('COUNTED','LINE_ADDED','CONFIRMED_MATCH','IMPORTED')", sql);
    }

    [Fact]
    public void ImportAndConfirmMatchUseTableValuedParametersAndAuditEvents()
    {
        string sql = Read("206_MES_StocktakeControls.sql");
        Assert.Contains("CREATE TYPE MES.FVN_StocktakeCountImportRow", sql);
        Assert.Contains("@Rows MES.FVN_StocktakeCountImportRow READONLY", sql);
        Assert.Contains("'CONFIRMED_MATCH'", sql);
        Assert.Contains("FVN_StocktakeImportBatch", sql);
        Assert.Contains("@AllOrNothing", sql);
        string repo = Read("MesStocktakeRepository.source.cs");
        Assert.Contains("SqlDbType.Structured", repo);
        Assert.Contains("MES.usp_FVN_Stocktake_ImportCounts", repo);
        Assert.Contains("MES.usp_FVN_Stocktake_ConfirmMatch", repo);
        string form = Read("FormMesStocktake.source.cs");
        Assert.Contains("ImportCountsFromExcel", form);
        Assert.Contains("PrintCountSheet", form);
        Assert.Contains("ConfirmMatchAll", form);
        Assert.Contains("FreezeWarehouse", form);
    }
}
