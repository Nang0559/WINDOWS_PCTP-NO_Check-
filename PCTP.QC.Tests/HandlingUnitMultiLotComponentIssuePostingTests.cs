using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitMultiLotComponentIssuePostingTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void WipBalanceViewRetains306aContractAndAttributesEventsByHuAndLot()
    {
        string sql = Read("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql");
        Assert.Contains("AS EffectivePackedQty", sql, StringComparison.Ordinal);
        Assert.Contains("AS PartNotIssuedQty", sql, StringComparison.Ordinal);
        Assert.Contains("AS SplitOutQty", sql, StringComparison.Ordinal);
        Assert.Contains("AS SplitInQty", sql, StringComparison.Ordinal);
        Assert.Contains("AS MergeOutQty", sql, StringComparison.Ordinal);
        Assert.Contains("AS MergeInQty", sql, StringComparison.Ordinal);
        Assert.Contains("AND e.MaterialLotId=c.MaterialLotId", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentIssueUsesPersistedLotAllocationAndSingleLotWorker()
    {
        string sql = Read("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql");
        Assert.Contains("usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot", sql, StringComparison.Ordinal);
        Assert.Contains("@MaterialLotId bigint,@SuppressResult bit=0", sql, StringComparison.Ordinal);
        Assert.Contains("b.EffectivePackedQty-ISNULL(x.AttributedQty,0)", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_HandlingUnitMultiLotPostingLine", sql, StringComparison.Ordinal);
        Assert.Contains("RequestFingerprint", sql, StringComparison.Ordinal);
        Assert.Contains("ChildIdempotencyKey", sql, StringComparison.Ordinal);
        Assert.Contains("CASE WHEN @LotCount=1 THEN @IdempotencyKey", sql, StringComparison.Ordinal);
        Assert.Contains("@SuppressResult=1", sql, StringComparison.Ordinal);
        Assert.Contains("b.MaterialLotId=c.MaterialLotId", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void LegacyRetryIsReplayedAndMultiLotModeIsNotEnabled()
    {
        string sql = Read("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql");
        Assert.Contains("Replay a completed pre-310 single-LOT request", sql, StringComparison.Ordinal);
        Assert.Contains("MULTILOT_HU_MODE", sql, StringComparison.Ordinal);
        Assert.Contains("MULTILOT_HU_MODE vẫn BLOCK", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_HandlingUnitFeatureFlag", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRefusesToRemoveCommittedIssueAllocations()
    {
        string sql = Read("310_ROLLBACK.sql");
        Assert.Contains("OperationCode='COMPONENT_ISSUE'", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61052", sql, StringComparison.Ordinal);
        Assert.Contains("OriginalDefinition", sql, StringComparison.Ordinal);
    }
}
