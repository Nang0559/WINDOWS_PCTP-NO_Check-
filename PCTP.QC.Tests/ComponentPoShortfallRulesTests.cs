using System;
using PCTP.Modules.KhoLinhKien;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Xử lý thiếu hàng của PO linh kiện (migration 220): quy tắc bật nút, số lượng còn chờ, số tem bù, lý do bắt buộc.</summary>
public sealed class ComponentPoShortfallRulesTests
{
    [Theory]
    [InlineData(100, 40, 0, 60)]
    [InlineData(100, 40, 60, 0)]
    [InlineData(100, 100, 0, 0)]
    [InlineData(100, 70, 40, 0)]   // dữ liệu lệch không bao giờ cho số âm
    public void Outstanding_is_order_minus_received_minus_short_closed(decimal order, decimal received, decimal shortClosed, decimal expected)
    {
        Assert.Equal(expected, ComponentPoShortfallRules.Outstanding(order, received, shortClosed));
    }

    [Theory]
    [InlineData(ComponentPoStatus.Draft, false)]
    [InlineData(ComponentPoStatus.Validated, false)]
    [InlineData(ComponentPoStatus.Released, true)]
    [InlineData(ComponentPoStatus.PartiallyReceived, true)]
    [InlineData(ComponentPoStatus.Received, false)]
    [InlineData(ComponentPoStatus.Closed, false)]
    [InlineData(ComponentPoStatus.Cancelled, false)]
    public void Short_close_line_only_while_order_is_open_for_receiving(int status, bool expected)
    {
        Assert.Equal(expected, ComponentPoShortfallRules.CanShortCloseLine(status));
    }

    [Theory]
    [InlineData(ComponentPoStatus.Released, "ISSUED", 0, true)]
    [InlineData(ComponentPoStatus.PartiallyReceived, "issued", 0, true)]
    [InlineData(ComponentPoStatus.Released, "ISSUED", 5, false)]            // đã nhận một phần: cần trả hàng
    [InlineData(ComponentPoStatus.Released, "PARTIALLY_RECEIVED", 5, false)]
    [InlineData(ComponentPoStatus.Released, "RECEIVED", 10, false)]
    [InlineData(ComponentPoStatus.Released, "CANCELLED", 0, false)]         // đã thu hồi rồi
    [InlineData(ComponentPoStatus.Closed, "ISSUED", 0, false)]
    [InlineData(ComponentPoStatus.Received, "ISSUED", 0, false)]
    public void Void_lot_needs_an_unreceived_issued_lot_on_an_open_order(int status, string lotStatus, double received, bool expected)
    {
        Assert.Equal(expected, ComponentPoShortfallRules.CanVoidLot(status, lotStatus, (decimal)received));
    }

    [Theory]
    [InlineData(ComponentPoStatus.Released, true)]
    [InlineData(ComponentPoStatus.PartiallyReceived, true)]
    [InlineData(ComponentPoStatus.Received, true)]     // nhận dư / mở lại phần đã chốt thiếu
    [InlineData(ComponentPoStatus.Closed, false)]
    [InlineData(ComponentPoStatus.Cancelled, false)]
    [InlineData(ComponentPoStatus.Draft, false)]
    public void Reissue_is_allowed_from_released_to_received(int status, bool expected)
    {
        Assert.Equal(expected, ComponentPoShortfallRules.CanReissue(status));
    }

    [Fact]
    public void Uncovered_counts_only_quantity_without_an_active_label()
    {
        // Đặt 7.200, nhận 2.400 trên 1 tem, 2 tem 2.400 còn lại bị thu hồi: tem hoạt động chỉ còn 2.400 => thiếu tem cho 4.800.
        Assert.Equal(4800m, ComponentPoShortfallRules.Uncovered(7200m, 0m, 2400m));
        // Sau khi chốt thiếu 4.800 thì không còn gì cần cấp.
        Assert.Equal(0m, ComponentPoShortfallRules.Uncovered(7200m, 4800m, 2400m));
    }

    [Theory]
    [InlineData(4800, 2400, 2)]
    [InlineData(4801, 2400, 3)]
    [InlineData(100, 2400, 1)]
    public void Label_count_follows_pack_size(decimal qty, decimal pack, int expected)
    {
        Assert.Equal(expected, ComponentPoShortfallRules.LabelCount(qty, pack));
    }

    [Fact]
    public void Label_count_rejects_empty_work_and_bad_pack_and_too_many_labels()
    {
        Assert.Throws<ArgumentException>(() => ComponentPoShortfallRules.LabelCount(0, 10));
        Assert.Throws<ArgumentException>(() => ComponentPoShortfallRules.LabelCount(10, 0));
        Assert.Throws<InvalidOperationException>(() => ComponentPoShortfallRules.LabelCount(5001, 1));
        Assert.Equal(5000, ComponentPoShortfallRules.LabelCount(5000, 1));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    public void Every_exception_action_needs_a_reason(string reason)
    {
        Assert.Throws<ArgumentException>(() => ComponentPoShortfallRules.RequireReason(reason, "chốt thiếu"));
    }

    [Fact]
    public void Reason_is_trimmed()
    {
        Assert.Equal("NCC hết hàng", ComponentPoShortfallRules.RequireReason("  NCC hết hàng \r\n", "chốt thiếu"));
    }
}
