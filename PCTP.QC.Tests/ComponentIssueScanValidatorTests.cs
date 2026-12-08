using System;
using System.Data;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Kiểm tra từng điều kiện khi quét QR thùng ở màn hình Xuất linh kiện sản xuất (phiếu yêu cầu → PART → WIP).</summary>
public sealed class ComponentIssueScanValidatorTests
{
    private const string RequestNo = "RQ20261204-00001";

    private static DataTable Demand(decimal outstanding = 1000m)
    {
        var t = new DataTable();
        t.Columns.Add("ComponentPartNo", typeof(string));
        t.Columns.Add("ComponentDemandLineId", typeof(long));
        t.Columns.Add("OutstandingQty", typeof(decimal));
        t.Rows.Add("22105-K1N-V000", 216L, outstanding);
        t.Rows.Add("22110-K3A-V200-SEAL", 217L, 1000m);
        return t;
    }

    private static DataTable Lot(string part, decimal labelQty, string area = "PART", string state = "AVAILABLE", decimal available = 1000m, bool withSlot = true)
    {
        var t = new DataTable();
        t.Columns.Add("PartNo", typeof(string));
        t.Columns.Add("PartDescription", typeof(string));
        t.Columns.Add("LabelQty", typeof(decimal));
        t.Columns.Add("AreaCode", typeof(string));
        t.Columns.Add("StockState", typeof(string));
        t.Columns.Add("AvailableQty", typeof(decimal));
        t.Columns.Add("SlotId", typeof(int));
        t.Columns.Add("MaterialLotId", typeof(long));
        t.Rows.Add(part, "DESC", labelQty, area, state, available, withSlot ? (object)7 : DBNull.Value, 99L);
        return t;
    }

    private static ComponentIssueScanResult Scan(string raw, DataTable demand, DataTable lot,
        Func<string, int> queuedSeq = null, Func<long, decimal> queuedQty = null)
    {
        return ComponentIssueScanValidator.Evaluate(raw, RequestNo, demand, lotNo => lot,
            queuedSeq ?? (l => 0), queuedQty ?? (id => 0m));
    }

    [Theory]
    [InlineData("FVN1|261202828798803", "261202828798803")]
    [InlineData("fvn1|261202828798803 ", "261202828798803")]
    [InlineData("261202828798803", "261202828798803")]
    public void Qr_prefix_is_optional_and_stripped(string raw, string expected)
    {
        Assert.Equal(expected, ComponentIssueScanValidator.ParseLotNo(raw));
    }

    [Fact]
    public void Valid_label_is_accepted_for_the_matching_request_line()
    {
        var r = Scan("FVN1|LOT1", Demand(), Lot("22105-K1N-V000", 400m, available: 400m));
        Assert.Equal(ComponentIssueScanStatus.Ok, r.Status);
        Assert.Equal(216L, r.DemandLineId);
        Assert.Equal(400m, r.PlanQty);
        Assert.Equal(99L, r.MaterialLotId);
        Assert.Equal(7, r.FromSlotId);
    }

    [Fact]
    public void Part_that_is_not_on_the_request_is_rejected_with_the_request_number()
    {
        // ảnh lỗi thực tế: tem RETAINER 23123-KFL-8501 quét vào phiếu không có linh kiện đó
        var r = Scan("FVN1|LOT2", Demand(), Lot("23123-KFL-8501", 4800m));
        Assert.Equal(ComponentIssueScanStatus.Err, r.Status);
        Assert.Contains("23123-KFL-8501 KHÔNG thuộc phiếu " + RequestNo, r.Message);
    }

    [Fact]
    public void Lot_that_is_not_in_mes_is_rejected()
    {
        var r = ComponentIssueScanValidator.Evaluate("FVN1|NOPE", RequestNo, Demand(), l => new DataTable(), l => 0, id => 0m);
        Assert.Equal(ComponentIssueScanStatus.Err, r.Status);
        Assert.Contains("không có trong MES", r.Message);
    }

    [Theory]
    [InlineData("WIP", "AVAILABLE", 100, true)]     // không ở kho PART
    [InlineData("PART", "HOLD", 100, true)]         // đang bị giữ / khóa
    [InlineData("PART", "AVAILABLE", 0, true)]      // đã xuất hết
    [InlineData("PART", "AVAILABLE", 100, false)]   // chưa có slot
    public void Label_without_available_part_stock_is_rejected(string area, string state, int available, bool withSlot)
    {
        var r = Scan("FVN1|LOT3", Demand(), Lot("22105-K1N-V000", 100m, area, state, available, withSlot));
        Assert.Equal(ComponentIssueScanStatus.Err, r.Status);
        Assert.Contains("chưa có tồn khả dụng ở kho PART", r.Message);
    }

    [Fact]
    public void Line_already_covered_by_queued_labels_rejects_further_labels()
    {
        var r = Scan("FVN1|LOT4", Demand(400m), Lot("22105-K1N-V000", 400m), queuedQty: id => id == 216L ? 400m : 0m);
        Assert.Equal(ComponentIssueScanStatus.Err, r.Status);
        Assert.Contains("đã đủ số lượng", r.Message);
    }

    [Fact]
    public void Request_needing_less_than_the_lot_issues_only_what_is_needed_and_warns()
    {
        var r = Scan("FVN1|LOT5", Demand(400m), Lot("22105-K1N-V000", 1000m, available: 1000m), queuedQty: id => 150m);
        Assert.Equal(ComponentIssueScanStatus.Warn, r.Status);
        Assert.Equal(250m, r.PlanQty);          // 400 cần − 150 đã chờ
        Assert.Contains("phần còn lại ở lại PART", r.Message);
    }

    [Fact]
    public void Label_partly_issued_before_warns_about_the_smaller_stock()
    {
        var r = Scan("FVN1|LOT6", Demand(), Lot("22105-K1N-V000", 800m, available: 300m));
        Assert.Equal(ComponentIssueScanStatus.Warn, r.Status);
        Assert.Equal(300m, r.PlanQty);
        Assert.Contains("nhỏ hơn SL trên tem", r.Message);
    }

    [Fact]
    public void Same_label_twice_is_a_duplicate_and_never_reaches_the_database()
    {
        bool looked = false;
        var r = ComponentIssueScanValidator.Evaluate("FVN1|LOT7", RequestNo, Demand(),
            l => { looked = true; return new DataTable(); }, l => 3, id => 0m);
        Assert.Equal(ComponentIssueScanStatus.Duplicate, r.Status);
        Assert.Contains("dòng #3", r.Message);
        Assert.False(looked);
    }

    [Fact]
    public void Empty_or_oversized_qr_is_rejected_as_invalid()
    {
        var r = Scan("FVN1|" + new string('9', 121), Demand(), Lot("22105-K1N-V000", 1m));
        Assert.Equal(ComponentIssueScanStatus.Err, r.Status);
        Assert.Contains("QR không hợp lệ", r.Message);
        Assert.Equal(ComponentIssueScanStatus.Err, Scan("FVN1|", Demand(), Lot("22105-K1N-V000", 1m)).Status);
    }

    [Fact]
    public void Two_tems_of_the_same_lot_are_not_duplicates_of_each_other()
    {
        string seen = null;
        var r = Scan("FVN1|261207A0021A02E3|2", Demand(), Lot("22105-K1N-V000", 400m, available: 400m),
            queuedSeq: k => { seen = k; return k == "261207A0021A02E3|1" ? 1 : 0; });
        Assert.Equal("261207A0021A02E3|2", seen);
        Assert.NotEqual(ComponentIssueScanStatus.Duplicate, r.Status);
        Assert.Equal("261207A0021A02E3", r.LotNo);
    }

    [Fact]
    public void Same_tem_scanned_twice_is_a_duplicate_even_in_the_aggregated_lot()
    {
        var r = Scan("FVN1|261207A0021A02E3|1", Demand(), Lot("22105-K1N-V000", 400m),
            queuedSeq: k => k == "261207A0021A02E3|1" ? 4 : 0);
        Assert.Equal(ComponentIssueScanStatus.Duplicate, r.Status);
        Assert.Contains("dòng #4", r.Message);
    }
}
