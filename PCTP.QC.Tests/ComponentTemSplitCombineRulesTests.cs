using System.Collections.Generic;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentTemSplitCombineRulesTests
{
    [Fact]
    public void Same_lot_partial_cartons_can_be_topped_up_within_pack()
    {
        string problem = CartonMergeRules.CheckTopUp(
            new Dictionary<long, decimal> { [1] = 20m },
            new Dictionary<long, decimal> { [1] = 30m }, 30m, 50m, id => "LOT-A", out var merged);

        Assert.Null(problem);
        Assert.Equal(50m, merged[1]);
    }

    [Fact]
    public void Same_lot_full_carton_cannot_be_used_to_top_up()
    {
        string problem = CartonMergeRules.CheckTopUp(
            new Dictionary<long, decimal> { [1] = 30m },
            new Dictionary<long, decimal> { [1] = 50m }, 20m, 50m, id => "LOT-A", out _);

        Assert.Contains("thùng lẻ", problem);
    }

    [Fact]
    public void Combined_quantity_cannot_exceed_pack()
    {
        string problem = CartonMergeRules.CheckTopUp(
            new Dictionary<long, decimal> { [1] = 30m },
            new Dictionary<long, decimal> { [2] = 30m }, 30m, 50m,
            id => id == 1 ? "LOT-A" : "LOT-B", out _);

        Assert.Contains("vượt quy cách", problem);
    }
}
