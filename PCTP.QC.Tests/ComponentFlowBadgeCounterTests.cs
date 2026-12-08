using System;
using System.Data;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Số đếm việc cần làm trên sơ đồ Quản lý linh kiện MES.</summary>
public sealed class ComponentFlowBadgeCounterTests
{
    private static readonly DateTime Now = new DateTime(2026, 12, 8, 3, 0, 0, DateTimeKind.Utc);

    private static DataTable Table(params (string Name, Type Type)[] columns)
    {
        var table = new DataTable();
        foreach (var c in columns) table.Columns.Add(c.Name, c.Type);
        return table;
    }

    [Fact]
    public void Orders_are_counted_per_workflow_step_and_site()
    {
        var orders = Table(("SiteCode", typeof(string)), ("StatusCode", typeof(int)));
        foreach (int status in new[] { 0, 0, 10, 20, 30, 40, 50, 900 }) orders.Rows.Add("VN2W", status);
        orders.Rows.Add("OTHER", 0);

        var badges = ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource { Orders = orders }, "VN2W", Now);

        Assert.Equal(6, badges["upload"].Count);
        Assert.Equal(2, badges["validate"].Count);
        Assert.Equal(1, badges["release"].Count);
        Assert.Equal(2, badges["receive"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Warn, badges["receive"].Level);
        Assert.Equal(3, ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource { Orders = orders }, null, Now)["validate"].Count);
    }

    [Fact]
    public void Only_released_unprinted_unreceived_lots_wait_for_a_label()
    {
        var lots = Table(("SiteCode", typeof(string)), ("ComponentLotId", typeof(long)), ("IsPrinted", typeof(bool)),
            ("ReceivedQty", typeof(decimal)), ("PoStatus", typeof(string)));
        lots.Rows.Add("VN2W", 1L, false, 0m, "RELEASED");
        lots.Rows.Add("VN2W", 2L, false, 0m, "PARTIALLY_RECEIVED");
        lots.Rows.Add("VN2W", 3L, true, 0m, "RELEASED");
        lots.Rows.Add("VN2W", 4L, false, 5m, "RELEASED");
        lots.Rows.Add("VN2W", 5L, false, 0m, "CLOSED");
        lots.Rows.Add("VN2W", DBNull.Value, false, 0m, "RELEASED");

        Assert.Equal(2, ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource { Lots = lots }, "VN2W", Now)["print"].Count);
    }

    [Fact]
    public void Open_requests_split_into_not_started_and_partial_and_flag_overdue()
    {
        var requests = Table(("Status", typeof(string)), ("NeededAtUtc", typeof(DateTime)));
        requests.Rows.Add("REQUESTED", Now.AddHours(-1));
        requests.Rows.Add("REQUESTED", DBNull.Value);
        requests.Rows.Add("PARTIAL", Now.AddHours(1));

        var badges = ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource { Requests = requests }, "VN2W", Now);

        Assert.Equal(3, badges["request"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Alert, badges["request"].Level);
        Assert.Equal(2, badges["issue"].Count);
        Assert.Equal(1, badges["wipmove"].Count);
        Assert.Equal(ComponentFlowBadgeLevel.Warn, badges["wipmove"].Level);
    }

    [Fact]
    public void Stock_counts_distinct_available_lots_and_caps_the_label()
    {
        var stock = Table(("SiteCode", typeof(string)), ("MaterialLotId", typeof(long)), ("StockState", typeof(string)),
            ("AvailableQty", typeof(decimal)));
        for (long i = 1; i <= 120; i++) stock.Rows.Add("VN2W", i, "AVAILABLE", 1m);
        stock.Rows.Add("VN2W", 1L, "AVAILABLE", 1m);     // cùng LOT, vị trí khác
        stock.Rows.Add("VN2W", 500L, "HOLD", 1m);
        stock.Rows.Add("VN2W", 501L, "AVAILABLE", 0m);

        var badge = ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource { Stock = stock }, "VN2W", Now)["stock"];

        Assert.Equal(120, badge.Count);
        Assert.Equal("99+", badge.Text);
    }

    [Fact]
    public void Unreadable_sources_produce_no_badge_instead_of_zero()
    {
        var badges = ComponentFlowBadgeCounter.Count(new ComponentFlowBadgeSource(), "VN2W", Now);
        Assert.Empty(badges);
    }
}
