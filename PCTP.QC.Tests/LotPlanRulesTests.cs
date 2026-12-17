using System;
using System.IO;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class LotPlanRulesTests
{
    [Theory]
    [InlineData(300, 300, LotScanDecision.Ok)]
    [InlineData(200, 300, LotScanDecision.Ok)]
    [InlineData(400, 300, LotScanDecision.NeedSplit)]
    [InlineData(0, 300, LotScanDecision.Reject)]
    [InlineData(100, 0, LotScanDecision.Reject)]
    public void Strict_remainder_rule(double avail, double need, LotScanDecision expected)
    {
        Assert.Equal(expected, LotPlanRules.Decide((decimal)avail, (decimal)need));
    }

    [Fact]
    public void Split_parts_put_take_first_and_sum_to_box()
    {
        var parts = LotPlanRules.SplitParts(400m, 300m);
        Assert.Equal(new[] { 300m, 100m }, parts);
    }

    [Fact]
    public void Split_refused_when_box_not_larger_than_need() =>
        Assert.Throws<InvalidOperationException>(() => LotPlanRules.SplitParts(300m, 300m));

    [Theory]
    [InlineData("OK", LotScanDecision.Ok)]
    [InlineData("need_split", LotScanDecision.NeedSplit)]
    [InlineData("REJECT", LotScanDecision.Reject)]
    [InlineData("", LotScanDecision.Reject)]
    public void Parses_sql_decision(string text, LotScanDecision expected) => Assert.Equal(expected, LotPlanRules.Parse(text));

    [Fact]
    public void Merge_only_when_more_than_one_box() { Assert.False(LotPlanRules.NeedsMerge(1)); Assert.True(LotPlanRules.NeedsMerge(2)); }

    [Fact]
    public void Migration_357_keeps_contract_markers()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "357_MES_LotFirstAllocationAndTemLedger.sql"));
        foreach (string marker in new[] { "usp_FVN_LotPlan_Create", "usp_FVN_LotPlan_CheckScan", "usp_FVN_LotPlan_RecordScan", "NEED_SPLIT",
                                          "UQ_FVN_LotPlanScan_HU", "vw_FVN_LotTemLedger", "Sai thứ tự FIFO" })
            Assert.Contains(marker, sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
    }
}
