using PCTP.Modules.NhapKho.ComponentReceiving;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>QR tem linh kiện trong mô hình LOT tập trung: FVN1|LOT|TEM (mới), FVN1|LOT (cũ), so khớp chính xác.</summary>
public sealed class ComponentLabelQrTests
{
    [Fact]
    public void New_label_carries_lot_and_tem_number()
    {
        Assert.True(ComponentLabelQr.TryParse("FVN1|261207A0021A02E3|3", true, out var lot, out var tem, out _));
        Assert.Equal("261207A0021A02E3", lot);
        Assert.Equal(3, tem);
    }

    [Fact]
    public void Legacy_label_without_tem_still_scans_and_keeps_its_lot_unchanged()
    {
        Assert.True(ComponentLabelQr.TryParse("FVN1|261207A0021A02E3-87-1", true, out var lot, out var tem, out _));
        Assert.Equal("261207A0021A02E3-87-1", lot);
        Assert.Equal(0, tem);
    }

    [Fact]
    public void New_canonical_prefix_is_read_like_the_legacy_one()
    {
        Assert.True(ComponentLabelQr.TryParse("FVN|261207A0021A02E3|3", true, out var lot, out var tem, out _));
        Assert.Equal(("261207A0021A02E3", 3), (lot, tem));
    }

    [Theory]
    [InlineData("FVN1|LOT|0")]
    [InlineData("FVN1|LOT|-2")]
    [InlineData("FVN1|LOT|x")]
    [InlineData("FVN1|LOT|")]
    [InlineData("FVN1|LOT|1|2")]
    [InlineData("FVN1||3")]
    [InlineData("FVN1|")]
    [InlineData("261207A0021A02E3|3")]
    public void Malformed_qr_is_rejected(string raw)
    {
        Assert.False(ComponentLabelQr.TryParse(raw, true, out _, out _, out var error));
        Assert.False(string.IsNullOrEmpty(error));
    }

    [Fact]
    public void Pallet_and_process_labels_are_not_component_tem_labels()
    {
        Assert.False(ComponentLabelQr.TryParse("FVN2|261207A0021A02E3|3", true, out _, out _, out _));
        Assert.False(ComponentLabelQr.TryParse("FVN2|PALLET-1", true, out _, out _, out _));
    }

    [Fact]
    public void Tems_of_one_lot_have_different_scan_keys_but_a_new_lot_is_never_a_prefix_match_of_an_old_one()
    {
        Assert.NotEqual(ComponentLabelQr.ScanKey("261207A0021A02E3", 1), ComponentLabelQr.ScanKey("261207A0021A02E3", 2));
        Assert.NotEqual("261207A0021A02E3", ComponentLabelQr.ScanKey("261207A0021A02E3-87-1", 0));
        Assert.Equal("261207A0021A02E3|3", ComponentLabelQr.ScanKey("261207A0021A02E3", 3));
    }

    [Fact]
    public void Printed_text_is_lot_dash_tem_and_legacy_lot_is_unchanged()
    {
        Assert.Equal("261207A0021A02E3-3", ComponentLabelQr.HumanText("261207A0021A02E3", 3));
        Assert.Equal("261207A0021A02E3-87-1", ComponentLabelQr.HumanText("261207A0021A02E3-87-1", 1));
        Assert.Equal("FVN1|261207A0021A02E3|3", ComponentLabelQr.Format("261207A0021A02E3", 3));
    }
}
