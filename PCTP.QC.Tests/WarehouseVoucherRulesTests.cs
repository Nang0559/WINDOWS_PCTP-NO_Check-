using System;
using System.IO;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Quy tắc chứng từ KHO LINH KIỆN tự khai báo (migration 196) và việc menu đã chuyển sang màn mới.</summary>
public sealed class WarehouseVoucherRulesTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Theory]
    [InlineData("FVN-HU:ABC123", false)]
    [InlineData("fvn-hu:abc", false)]
    [InlineData("FVN1|261208A001SA00JS|15", true)]   // tem nhập hàng = QR thùng (migration 224)
    [InlineData("fvn1|261208A001SA00JS|1", true)]
    [InlineData("FVN1|LOT-001", true)]                // tem cũ không mang số tem
    [InlineData("FVN1|261208A001SA00JS|0", false)]
    [InlineData("FVN1|261208A001SA00JS|x", false)]
    [InlineData("FVN1|A|1|2", false)]
    [InlineData("FVN1|", false)]
    [InlineData("LOT-001", false)]
    [InlineData("261208A001SA00JS", false)]           // LOT trần vẫn bị từ chối
    [InlineData("FVN-HU:", false)]
    [InlineData("", false)]
    public void Only_exact_carton_qr_is_accepted(string raw, bool expected) =>
        Assert.Equal(expected, WarehouseVoucherRules.IsHandlingUnitQr(raw));

    [Fact]
    public void Scan_quantity_defaults_to_the_smaller_of_line_remaining_and_carton_quantity()
    {
        Assert.Equal(40m, WarehouseVoucherRules.PlanScanQuantity(100m, 40m, null));
        Assert.Equal(25m, WarehouseVoucherRules.PlanScanQuantity(25m, 400m, null));
    }

    [Fact]
    public void Typed_quantity_must_be_positive_and_within_the_maximum()
    {
        Assert.Equal(10m, WarehouseVoucherRules.PlanScanQuantity(100m, 40m, 10m));
        Assert.Throws<InvalidOperationException>(() => WarehouseVoucherRules.PlanScanQuantity(100m, 40m, 41m));
        Assert.Throws<InvalidOperationException>(() => WarehouseVoucherRules.PlanScanQuantity(100m, 40m, 0m));
    }

    [Fact]
    public void Scan_is_rejected_when_the_line_is_complete_or_the_carton_is_empty()
    {
        Assert.Throws<InvalidOperationException>(() => WarehouseVoucherRules.PlanScanQuantity(0m, 40m, null));
        Assert.Throws<InvalidOperationException>(() => WarehouseVoucherRules.PlanScanQuantity(10m, 0m, null));
    }

    [Fact]
    public void Issue_goes_PART_to_WIP_and_return_goes_WIP_to_PART()
    {
        Assert.Equal("PART", WarehouseVoucherRules.SourceArea(WarehouseVoucherRules.NoTrackIssue));
        Assert.Equal("WIP", WarehouseVoucherRules.TargetArea(WarehouseVoucherRules.ExtraIssue));
        Assert.Equal("WIP", WarehouseVoucherRules.SourceArea(WarehouseVoucherRules.ReturnToPart));
        Assert.Equal("PART", WarehouseVoucherRules.TargetArea(WarehouseVoucherRules.ReturnToPart));
    }

    [Fact]
    public void Cannot_print_before_any_posting_is_recorded()
    {
        var full = new[] { new WarehouseVoucherLineState { PlannedQty = 10m, PostedQty = 10m } };
        Assert.NotNull(WarehouseVoucherRules.PrintBlockReason(0, full));
        Assert.Null(WarehouseVoucherRules.PrintBlockReason(1, full));
    }

    [Fact]
    public void A_short_line_needs_a_make_up_delivery_note_before_printing()
    {
        var shortNoNote = new[] { new WarehouseVoucherLineState { PlannedQty = 10m, PostedQty = 4m, ShortageNote = "  " } };
        var shortWithNote = new[] { new WarehouseVoucherLineState { PlannedQty = 10m, PostedQty = 4m, ShortageNote = "Giao bù ngày mai" } };
        Assert.NotNull(WarehouseVoucherRules.PrintBlockReason(1, shortNoNote));
        Assert.Null(WarehouseVoucherRules.PrintBlockReason(1, shortWithNote));
    }

    [Fact]
    public void Chung_tu_menu_opens_the_warehouse_voucher_screen_not_the_firm_demand_document_list()
    {
        string menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        int open = menu.IndexOf("private void OpenChungTuYeuCauLinhKien", StringComparison.Ordinal);
        Assert.True(open >= 0);
        int end = menu.IndexOf("SQL menu metadata can only reposition", open, StringComparison.Ordinal);
        string body = menu.Substring(open, end - open);
        Assert.Contains("FormChungTuKhoLinhKien", body);
        Assert.DoesNotContain("DocumentListForm", body);
        Assert.DoesNotContain("ComponentDemandIssueInputProvider", body);
    }

    [Fact]
    public void Posting_screen_records_stock_per_scanned_carton_and_gates_printing()
    {
        string form = Read("FormLapChungTuKhoLinhKien.source.cs");
        Assert.Contains("_repo.PostCarton(", form);
        Assert.Contains("PrintBlockReason", form);
        Assert.Contains("GetPrint(", form);
        Assert.Contains("MES.COMPONENT_ISSUE", form);
        string sql = Read("196_MES_WarehouseComponentVoucher.sql");
        Assert.Contains("THROW 61191", sql);   // chưa ghi nhận → không in
        Assert.Contains("THROW 61192", sql);   // chưa đủ mà thiếu ghi chú giao bù → không in
    }
}
