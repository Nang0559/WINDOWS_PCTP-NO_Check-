using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitLifecycleRulesContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void MultiLotContentReplacesOneLotConstraintAndGuardsLegacyReaders()
    {
        string sql = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        Assert.Contains("DROP CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot", sql, StringComparison.Ordinal);
        Assert.Contains("UQ_FVN_HUContent_HuLot UNIQUE(HandlingUnitId,MaterialLotId)", sql, StringComparison.Ordinal);
        Assert.Contains("59713", sql, StringComparison.Ordinal); // one PartNo per HU
        Assert.Contains("59714", sql, StringComparison.Ordinal); // multi-LOT only from SPLIT/MERGE output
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
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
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
        Assert.Contains("UQ_FVN_HandlingUnitContent_OneLot UNIQUE(HandlingUnitId)", sql, StringComparison.Ordinal);
    }
}
