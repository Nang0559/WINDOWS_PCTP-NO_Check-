using System.Collections.Generic;
using System.Linq;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class CartonMergeTopUpRulesTests
{
    private static string Check(IDictionary<long, decimal> main, IDictionary<long, decimal> donor, decimal take, out SortedDictionary<long, decimal> merged)
    {
        return CartonMergeRules.CheckTopUp(main, donor, take, 50m, id => "LOT" + id, out merged);
    }

    [Fact]
    public void Same_lot_partial_cartons_merge_into_one_carton()
    {
        string problem = Check(new Dictionary<long, decimal> { { 1, 20m } }, new Dictionary<long, decimal> { { 1, 30m } }, 30m, out var merged);
        Assert.Null(problem);
        Assert.Equal(50m, merged[1]);
        Assert.Single(merged);
    }

    [Fact]
    public void Same_lot_top_up_from_whole_carton_is_rejected()
    {
        string problem = Check(new Dictionary<long, decimal> { { 1, 20m } }, new Dictionary<long, decimal> { { 1, 50m } }, 30m, out var merged);
        Assert.NotNull(problem);
        Assert.Null(merged);
    }

    [Fact]
    public void Different_lot_top_up_keeps_each_lot_quantity()
    {
        string problem = Check(new Dictionary<long, decimal> { { 1, 20m } }, new Dictionary<long, decimal> { { 2, 50m } }, 30m, out var merged);
        Assert.Null(problem);
        Assert.Equal(20m, merged[1]);
        Assert.Equal(30m, merged[2]);
    }

    [Fact]
    public void Multi_lot_base_carton_can_be_topped_up_and_keeps_lot_lines()
    {
        var main = new Dictionary<long, decimal> { { 1, 10m }, { 2, 15m } };
        string problem = Check(main, new Dictionary<long, decimal> { { 3, 40m } }, 25m, out var merged);
        Assert.Null(problem);
        Assert.Equal(new[] { 10m, 15m, 25m }, merged.Values.ToArray());
        Assert.Equal(50m, merged.Values.Sum());
    }

    [Fact]
    public void Multi_lot_donor_must_be_taken_whole()
    {
        var donor = new Dictionary<long, decimal> { { 2, 10m }, { 3, 15m } };
        Assert.NotNull(Check(new Dictionary<long, decimal> { { 1, 20m } }, donor, 10m, out var none));
        Assert.Null(none);
        string problem = Check(new Dictionary<long, decimal> { { 1, 20m } }, donor, 25m, out var merged);
        Assert.Null(problem);
        Assert.Equal(20m, merged[1]);
        Assert.Equal(10m, merged[2]);
        Assert.Equal(15m, merged[3]);
    }

    [Fact]
    public void Multi_lot_donor_sharing_a_lot_with_base_still_needs_partial_cartons()
    {
        var main = new Dictionary<long, decimal> { { 1, 20m } };
        var donor = new Dictionary<long, decimal> { { 1, 10m }, { 2, 15m } };
        Assert.Null(Check(main, donor, 25m, out var merged));
        Assert.Equal(30m, merged[1]);
        Assert.Equal(15m, merged[2]);
    }

    [Fact]
    public void Total_cannot_exceed_pack_and_pack_is_required()
    {
        Assert.NotNull(Check(new Dictionary<long, decimal> { { 1, 40m } }, new Dictionary<long, decimal> { { 2, 50m } }, 20m, out _));
        Assert.Equal(CartonMergeRules.NoPackMessage,
            CartonMergeRules.CheckTopUp(new Dictionary<long, decimal> { { 1, 20m } }, new Dictionary<long, decimal> { { 2, 50m } }, 10m, null, null, out _));
    }

    [Fact]
    public void Whole_base_carton_is_not_topped_up()
    {
        Assert.NotNull(Check(new Dictionary<long, decimal> { { 1, 50m } }, new Dictionary<long, decimal> { { 2, 50m } }, 10m, out _));
    }
}
