using System.Linq;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Khách chưa khai báo Delivery.Labels (ví dụ HVN MP) không còn bị chặn bởi
/// "Khách hàng chưa khai báo định dạng tem": dùng định nghĩa mặc định tương đương parser cứng.
/// </summary>
public sealed class DefaultCustomerLabelSpecTests
{
    private const string Fcc = "2611280351720090160015590100:28130-KWW-7403-HTVG:28/11/2026:100";
    private const string Hvn = "26121106004582:28130KWW 7403:28130KWW 7403  \nzzz;100;3c4;";

    private static CustomerLabelSpec Spec() => DefaultCustomerLabelSpec.Create(coGear: false, coNhieuNhaMay: true);

    [Fact]
    public void Customer_with_gear_must_declare_labels_explicitly()
    {
        Assert.Null(DefaultCustomerLabelSpec.Create(coGear: true, coNhieuNhaMay: false));
    }

    [Fact]
    public void Default_spec_is_valid()
    {
        Assert.Empty(Spec().Validate());
        Assert.Empty(DefaultCustomerLabelSpec.Create(false, false).Validate());
    }

    [Fact]
    public void Fcc_label_is_parsed_as_FCC_with_lot_part_and_qty()
    {
        Assert.True(Spec().TryParse(Fcc, out var label, out var error), error);
        Assert.Equal("FCC-4", label.FormatName);
        Assert.True(label.IsRole(LabelRole.Fcc));
        Assert.Equal("2611280351720090160015590100", label.Get(LabelKey.LotNo));
        Assert.Equal("28130-KWW-7403-HTVG", label.Get(LabelKey.PartNo));
        Assert.True(label.TryGetInt(LabelKey.Qty, out int qty));
        Assert.Equal(100, qty);
    }

    [Theory]
    [InlineData("26121106004582:28130KWW 7403:28130KWW 7403  \nzzz;100;3c4;")]
    [InlineData("26121106004582:28130KWW 7403:28130KWW 7403  \r\nzzz;100;3c4;")]
    [InlineData("26121106004582:28130KWW 7403:28130KWW 7403  zzz;100;3c4;")]
    [InlineData("26121106004582:28130KWW 7403:28130KWW 7403  \u001Dzzz;100;3c4;")]
    public void Hvn_label_is_parsed_as_CUSTOMER_with_part_and_qty_whatever_the_line_break(string raw)
    {
        Assert.True(Spec().TryParse(raw, out var label, out var error), error);
        Assert.Equal("HVN-TAGGED", label.FormatName);
        Assert.True(label.IsRole(LabelRole.Customer));
        Assert.Equal("28130KWW7403", label.Get(LabelKey.PartNo));
        Assert.True(label.TryGetInt(LabelKey.Qty, out int qty));
        Assert.Equal(100, qty);
        Assert.False(label.Has(LabelKey.LotNo)); // LOT của khách không được so với LOT FCC
        Assert.Equal(LabelPairing.Lot, label.EffectivePairing);
    }

    [Fact]
    public void Router_classifies_both_scans_in_either_order()
    {
        var spec = Spec();
        Assert.Equal(DeliveryScanKind.Fcc, DeliveryScanRouter.Classify(spec, Fcc).Kind);
        var hvn = DeliveryScanRouter.Classify(spec, Hvn);
        Assert.Equal(DeliveryScanKind.Customer, hvn.Kind);
        Assert.Null(hvn.Error);
    }

    [Fact]
    public void Fcc_and_hvn_labels_pair_even_though_their_lots_differ()
    {
        Assert.True(DeliveryLabelPairComparer.TryCompare(Spec(), Fcc, Hvn, x => x, out var pair, out var error), error);
        Assert.Equal("2611280351720090160015590100", pair.LotNo);
        Assert.Equal(100, pair.Qty);
    }

    [Fact]
    public void Quantity_mismatch_between_the_two_labels_is_still_rejected()
    {
        string hvn200 = Hvn.Replace(";100;", ";200;");
        Assert.False(DeliveryLabelPairComparer.TryCompare(Spec(), Fcc, hvn200, x => x, out _, out var error));
        Assert.Contains("khác số lượng", error);
    }

    [Fact]
    public void Hvn_label_without_quantity_is_rejected_not_guessed()
    {
        Assert.False(Spec().TryParse("26121106004582:28130KWW 7403:28130KWW 7403  \nzzz;;3c4;", out _, out _));
    }

    [Fact]
    public void Fcc_label_is_not_taken_by_the_hvn_formats_and_vice_versa()
    {
        Assert.Equal("FCC-4", Spec().TryParse(Fcc, out var a, out _) ? a.FormatName : null);
        Assert.NotEqual("FCC-4", Spec().TryParse(Hvn, out var b, out _) ? b.FormatName : null);
    }

    [Fact]
    public void Single_plant_customers_also_accept_the_six_field_total_label()
    {
        var spec = DefaultCustomerLabelSpec.Create(false, coNhieuNhaMay: false);
        Assert.Contains(spec.Formats, f => f.Name == "FCC-6");
        Assert.True(spec.TryParse("L:P:20261128:10:C1:T1", out var label, out var error), error);
        Assert.Equal("FCC-6", label.FormatName);
        Assert.DoesNotContain(Spec().Formats, f => f.Name == "FCC-6");
    }
}
