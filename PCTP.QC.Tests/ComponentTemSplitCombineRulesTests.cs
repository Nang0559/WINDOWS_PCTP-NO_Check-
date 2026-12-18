using System.Collections.Generic;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentTemSplitCombineRulesTests
{
    [Fact]
    public void Same_lot_is_allowed_only_for_partial_cartons_within_pack()
    {
        string valid = ComponentTemSplitCombineRules.ValidateCombine(
            new[] { "P1", "P1" }, new[] { "A", "A" }, new[] { "q20", "q30" },
            new[] { 20m, 30m }, new[] { 20m, 30m }, 50m);
        Assert.Null(valid);

        string full = ComponentTemSplitCombineRules.ValidateCombine(
            new[] { "P1", "P1" }, new[] { "A", "A" }, new[] { "q50", "q20" },
            new[] { 30m, 20m }, new[] { 50m, 20m }, 50m);   // lấy 30 từ thùng nguyên A50 để bù thùng lẻ A20: không được
        Assert.Contains("thùng lẻ", full);
    }

    [Fact]
    public void Same_lot_top_up_is_allowed_only_when_both_cartons_are_partial()
    {
        Assert.Null(ComponentTemSplitCombineRules.ValidateTopUp("A", 20m, "A", 30m, 30m, 50m));
        Assert.Contains("thùng lẻ", ComponentTemSplitCombineRules.ValidateTopUp("A", 20m, "A", 50m, 30m, 50m));
    }

    [Fact]
    public void Combined_quantity_cannot_exceed_pack()
    {
        string problem = ComponentTemSplitCombineRules.ValidateCombine(
            new[] { "P1", "P1" }, new[] { "A", "B" }, new[] { "q30a", "q30b" },
            new[] { 30m, 30m }, new[] { 30m, 30m }, 50m);
        Assert.Contains("vượt quy cách", problem);
    }
}
