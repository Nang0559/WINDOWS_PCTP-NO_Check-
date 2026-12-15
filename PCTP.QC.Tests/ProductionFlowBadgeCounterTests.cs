using System;
using System.Data;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Số đếm việc cần làm trên sơ đồ Điều hành sản xuất MES.</summary>
public sealed class ProductionFlowBadgeCounterTests
{
    private static readonly DateTime Today = new DateTime(2026, 12, 8);

    private static DataTable Dashboard()
    {
        var t = new DataTable();
        foreach (var name in new[] { "PlanStatus", "FlowStage", "OrderStatus" }) t.Columns.Add(name, typeof(string));
        t.Columns.Add("IsRelatedDepartment", typeof(bool));
        t.Columns.Add("ProductionDate", typeof(DateTime));
        foreach (var name in new[] { "ProductionOrderId", "ProductionLotCount", "OperationCount",
            "CompletedOperationCount", "PausedOperationCount" }) t.Columns.Add(name, typeof(long));
        return t;
    }

    private static void Add(DataTable t, string stage, string orderStatus, long lots = 0, long ops = 0, long done = 0,
        long paused = 0, int dayOffset = 0, string planStatus = "FIRM", bool related = false)
    {
        t.Rows.Add(planStatus, stage, (object)orderStatus ?? DBNull.Value, related, Today.AddDays(dayOffset),
            orderStatus == null ? (object)DBNull.Value : 1L, lots, ops, done, paused);
    }

    [Fact]
    public void Plan_lines_without_order_are_split_by_component_readiness()
    {
        var t = Dashboard();
        Add(t, "ORDER", null);
        Add(t, "COMPONENTS", null);
        Add(t, "PLAN", null, planStatus: "IMPORTED");   // chưa FIRM: không đếm
        Add(t, "ORDER", null, related: true);           // phòng ban liên quan: chỉ xem

        var badges = ProductionFlowBadgeCounter.Count(t, Today);

        Assert.Equal(2, badges["select"].Count);
        Assert.Equal(1, badges["create"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Normal, badges["create"].Level);
    }

    [Fact]
    public void Orders_are_counted_on_the_step_that_is_waiting()
    {
        var t = Dashboard();
        Add(t, "ORDER", "CREATED", dayOffset: -1);
        Add(t, "ORDER", "RELEASED");
        Add(t, "PRODUCTION", "RELEASED", lots: 1, ops: 2);
        Add(t, "PRODUCTION", "RUNNING", lots: 1, ops: 2, done: 1);
        Add(t, "DONE", "RUNNING", lots: 1, ops: 2, done: 2);
        Add(t, "PRODUCTION", "PAUSED", lots: 1, ops: 2, paused: 1);
        Add(t, "DONE", "COMPLETED", lots: 1, dayOffset: -3);
        Add(t, "DONE", "CLOSED", lots: 1);

        var badges = ProductionFlowBadgeCounter.Count(t, Today);

        Assert.Equal(1, badges["release"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Alert, badges["release"].Level);
        Assert.Equal(2, badges["start"].Count);
        Assert.Equal(1, badges["lot"].Count);
        Assert.Equal(4, badges["consume"].Count);
        Assert.Equal(2, badges["output"].Count);
        Assert.Equal(1, badges["complete"].Count);
        Assert.Equal(1, badges["resume"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Warn, badges["resume"].Level);
        Assert.Equal(1, badges["close"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Normal, badges["close"].Level);
    }

    [Fact]
    public void Missing_data_produces_no_badge_instead_of_zero()
    {
        Assert.Empty(ProductionFlowBadgeCounter.Count(null, Today));
    }
}
