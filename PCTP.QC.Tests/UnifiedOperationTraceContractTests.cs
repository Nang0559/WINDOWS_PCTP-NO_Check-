using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class UnifiedOperationTraceContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Trace_reads_posted_unified_operations_per_lot_line()
    {
        string s = Read("ComponentLotLifecycleRepository.source.cs");
        Assert.Contains("MES.FVN_HandlingUnitOperationLine", s, StringComparison.Ordinal);
        Assert.Contains("o.OperationStatus='POSTED'", s, StringComparison.Ordinal);
        Assert.Contains("o.OperationType IN ('SPLIT','MERGE')", s, StringComparison.Ordinal);
        Assert.Contains("HasHuOperation", s, StringComparison.Ordinal);
        Assert.Contains("HuOperationId = Convert.ToInt64(r[\"OperationId\"])", s, StringComparison.Ordinal);
        // Mỗi dòng LOT là một sự kiện của đúng LOT đó (không gán cả thùng nhiều LOT cho một LOT).
        Assert.Contains("WHERE o.SiteCode=@Site AND l.MaterialLotId IN (", s, StringComparison.Ordinal);
    }

    [Fact]
    public void Trace_still_reads_the_legacy_split_merge_ledger_for_old_history()
    {
        string s = Read("ComponentLotLifecycleRepository.source.cs");
        Assert.Contains("FVN_HandlingUnitSplitMergeLine", s, StringComparison.Ordinal);
        Assert.Contains("_hasSplitMerge == true", s, StringComparison.Ordinal);
    }

    [Fact]
    public void Multi_lot_carton_shows_every_lot_quantity_in_the_timeline()
    {
        string repo = Read("ComponentLotLifecycleRepository.source.cs");
        string node = Read("TraceTimelineNode.source.cs");
        Assert.Contains("HuLotBreakdown", repo, StringComparison.Ordinal);
        Assert.Contains("Chi tiết LOT trong thùng", node, StringComparison.Ordinal);
        Assert.Contains("Chứng từ HU #", node, StringComparison.Ordinal);
        Assert.Contains("FVN_HandlingUnitOperationLine", node, StringComparison.Ordinal);
    }
}
