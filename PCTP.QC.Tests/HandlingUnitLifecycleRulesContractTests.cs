using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitLifecycleRulesContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Phase1PreservesOneLotPerHuUntilLegacyReadersAreUpgraded()
    {
        string sql = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        Assert.Contains("Preserve the original one-LOT-per-HU unique constraint", sql, StringComparison.Ordinal);
        Assert.Contains("UQ_FVN_HandlingUnitContent_OneLot", sql, StringComparison.Ordinal);
        Assert.Contains("mỗi HU chỉ chứa đúng một MaterialLot", sql, StringComparison.Ordinal);
        Assert.Contains("59713", sql, StringComparison.Ordinal); // one PartNo per HU
        Assert.Contains("59714", sql, StringComparison.Ordinal); // one LOT per HU in Phase 1
        Assert.Contains("59712", sql, StringComparison.Ordinal); // RETIRED content frozen
    }

    [Fact]
    public void LifecycleChangesOnlyThroughTransitionProcedureAndMatrix()
    {
        string sql = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        Assert.Contains("FVN_HandlingUnitLifecycleTransition", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HULifecycle_Guard", sql, StringComparison.Ordinal);
        Assert.Contains("SESSION_CONTEXT(N''FVN_HU_TRANSITION'')", sql, StringComparison.Ordinal);
        Assert.Contains("'IN_STOCK','RETIRED','SPLIT_SOURCE_RETIRED'", sql, StringComparison.Ordinal);
        Assert.Contains("59742", sql, StringComparison.Ordinal); // idempotency key reuse
        Assert.Contains("59743", sql, StringComparison.Ordinal); // invalid transition
        Assert.DoesNotContain("CREATE OR ALTER",
            Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline),
            StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void SplitMergePostingValidatesBalanceNewOutputsAndSourceRetirement()
    {
        string sql = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        foreach (string code in new[] { "59722", "59723", "59724", "59725", "59726", "59727", "59728", "59729" })
            Assert.Contains(code, sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUOperation_Guard", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUOperationLine_Guard", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnitOperation_Post", sql, StringComparison.Ordinal);
        Assert.Contains("MERGE_SOURCE_RETIRED", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void TerminalLifecycleStatesCannotRemainReusableThroughLegacySealedReaders()
    {
        string sql = Read("299_MES_HandlingUnitPhysicalStatusAndOperationPosting.sql");
        Assert.Contains("tr_FVN_HULifecycle_SyncPhysicalStatus", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUPhysicalStatus_Guard", sql, StringComparison.Ordinal);
        Assert.Contains("''RETIRED'',''CONSUMED'',''VOID'',''HOLD''", sql, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitStatus='SEALED'", sql, StringComparison.Ordinal);
        Assert.Contains("59910", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER",
            Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline),
            StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void SplitMergePostingIsAtomicAndHasExactMergeCardinality()
    {
        string sql = Read("299_MES_HandlingUnitPhysicalStatusAndOperationPosting.sql");
        Assert.Contains("59924", sql, StringComparison.Ordinal);
        Assert.Contains("59925", sql, StringComparison.Ordinal);
        Assert.Contains("59927", sql, StringComparison.Ordinal);
        Assert.Contains("59929", sql, StringComparison.Ordinal);
        Assert.Contains("59931", sql, StringComparison.Ordinal);
        Assert.Contains("BEGIN CATCH", sql, StringComparison.Ordinal);
        Assert.Contains("ROLLBACK TRANSACTION", sql, StringComparison.Ordinal);
        Assert.Contains("SPLIT/MERGE được phép POST", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ResolverCoversHuFgPalletAndSharedLabelIdentities()
    {
        string sql = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        Assert.Contains("usp_FVN_HandlingUnit_ResolveQr", sql, StringComparison.Ordinal);
        Assert.Contains("FG_VOUCHER", sql, StringComparison.Ordinal);
        Assert.Contains("LABEL_SUBJECT", sql, StringComparison.Ordinal);
        Assert.Contains("vw_FVN_HandlingUnitCurrent", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRefusesOnceNewRulesAreUsed()
    {
        string sql = Read("297_ROLLBACK.sql");
        Assert.Contains("59782", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UQ_FVN_HUContent_HuLot", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void SharedLabelMigration296EscapesDynamicVoidAndReportsMissingPrerequisites()
    {
        string sql = Read("296_MES_SharedLabelPrintIdentity.sql");
        string precheck = Read("296_PRECHECK_READONLY.sql");
        Assert.Contains("p.Status<>''VOID''", sql, StringComparison.Ordinal);
        Assert.Contains("DECLARE @Missing296Prerequisite TABLE", sql, StringComparison.Ordinal);
        Assert.Contains("SELECT ObjectName,ObjectType FROM @Missing296Prerequisite", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 59608", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_HandlingUnit_EnsureLabelIdentity", precheck, StringComparison.Ordinal);
        Assert.Contains("ObjectType", precheck, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline), StringComparison.OrdinalIgnoreCase);
    }
}
