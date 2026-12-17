using System;
using PCTP.Shared;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class QrKindRegistryTests
{
    [Theory]
    [InlineData("FVN|LOT-A|1", QrKind.Component, false)]
    [InlineData("FVN1|261208A001SA00JS|15", QrKind.Component, true)]
    [InlineData("fvn1|lot", QrKind.Component, true)]
    [InlineData("FVN|GH-VN2W-0007|1", QrKind.Component, false)]
    [InlineData("FVNFG|abc", QrKind.FinishedGood, false)]
    [InlineData("FVN-HU:3F2504E0-4F89-11D3-9A0C-0305E82C3301", QrKind.FinishedGood, true)]
    [InlineData("FVNWIP|x", QrKind.SemiFinished, false)]
    [InlineData("FVN2|PALLET-1", QrKind.PalletOrProcess, false)]
    [InlineData("  FVN1|LOT|2  ", QrKind.Component, true)]
    public void Classifies_by_prefix(string raw, QrKind kind, bool legacy)
    {
        Assert.Equal(kind, QrKindRegistry.Classify(raw, out var isLegacy));
        Assert.Equal(legacy, isLegacy);
    }

    [Theory]
    [InlineData("")]
    [InlineData(null)]
    [InlineData("FVN|")]
    [InlineData("FVN-HU:")]
    [InlineData("FVNX|abc")]
    [InlineData("28130-KWW-7403")]
    public void Unknown_when_no_prefix_or_empty_payload(string raw)
    {
        Assert.Equal(QrKind.Unknown, QrKindRegistry.Classify(raw));
    }

    [Fact]
    public void Fvn2_is_never_issued_to_another_kind()
    {
        Assert.Equal(new[] { "FVN2|" }, QrKindRegistry.AcceptedPrefixes(QrKind.PalletOrProcess));
        Assert.Equal("FVN|", QrKindRegistry.CanonicalPrefix(QrKind.Component));
        Assert.Equal(new[] { "FVNFG|", "FVN-HU:" }, QrKindRegistry.AcceptedPrefixes(QrKind.FinishedGood));
    }
}

public sealed class QrKindRegistryTemFormatTests
{
    [Fact]
    public void Same_format_for_every_kind_and_merged_lot_sits_in_lot_position()
    {
        QrKindRegistry.EmitCanonicalPrefixes = true;
        try
        {
            Assert.Equal("FVN|GH-VN2W-0007|1", QrKindRegistry.FormatTem(QrKind.Component, "GH-VN2W-0007", 1));
            Assert.Equal("FVNFG|GH-VN2W-0007|1", QrKindRegistry.FormatTem(QrKind.FinishedGood, "GH-VN2W-0007", 1));
            Assert.Equal("FVNWIP|GH-VN2W-0007|1", QrKindRegistry.FormatTem(QrKind.SemiFinished, "GH-VN2W-0007", 1));
        }
        finally { QrKindRegistry.EmitCanonicalPrefixes = false; }
    }

    [Fact]
    public void Until_switch_is_on_new_tem_still_print_legacy_component_prefix()
    {
        Assert.False(QrKindRegistry.EmitCanonicalPrefixes);
        Assert.Equal("FVN1|LOT|2", QrKindRegistry.FormatTem(QrKind.Component, "LOT", 2));
    }

    [Theory]
    [InlineData("FVNFG|GH-VN2W-0007|3", QrKind.FinishedGood, "GH-VN2W-0007", 3)]
    [InlineData("FVNWIP|L1|1", QrKind.SemiFinished, "L1", 1)]
    [InlineData("FVN|L1|9", QrKind.Component, "L1", 9)]
    [InlineData("FVN1|L1-87-1", QrKind.Component, "L1-87-1", 0)]
    public void Parses_lot_and_sequence(string raw, QrKind kind, string lot, int tem)
    {
        Assert.True(QrKindRegistry.TryParseTem(raw, out var k, out var l, out var t));
        Assert.Equal((kind, lot, tem), (k, l, t));
    }

    [Theory]
    [InlineData("FVN2|PALLET|1")]
    [InlineData("FVNFG|L|0")]
    [InlineData("FVNFG|L|1|2")]
    [InlineData("FVN-HU:3F2504E0-4F89-11D3-9A0C-0305E82C3301")]
    public void Rejects_non_tem_shapes(string raw)
    {
        Assert.False(QrKindRegistry.TryParseTem(raw, out _, out _, out _));
    }

    [Fact]
    public void Merged_lot_prefix_is_recognised() => Assert.True(QrKindRegistry.IsMergedLotCode("GH-VN2W-0007"));
}

public sealed class QrKindRegistryGuardTests
{
    [Theory]
    [InlineData(QrKind.PalletOrProcess)]
    [InlineData(QrKind.Unknown)]
    public void FormatTem_refuses_kinds_that_must_not_use_lot_stt_shape(QrKind kind)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => QrKindRegistry.FormatTem(kind, "L1", 1));
    }
}

public sealed class MergedTemLabelTests
{
    private static System.Data.DataTable Table(string qr, string chain = null, string merged = null)
    {
        var t = new System.Data.DataTable();
        foreach (var c in new[] { "QrPayload", "LotChain", "MergedLotCode" }) t.Columns.Add(c, typeof(string));
        t.Rows.Add(qr, chain, merged);
        return t;
    }

    [Fact]
    public void Merged_lot_in_qr_gets_title_and_code()
    {
        var r = PCTP.Shared.Labels.MergedTemLabel.Prepare(Table("FVNFG|GH-VN2W-0007|1", "L1-300,L2-200")).Rows[0];
        Assert.Equal("FCC – TEM GHÉP", r["LabelTitle"]);
        Assert.Equal("GH-VN2W-0007", r["MergedLotCode"]);
        Assert.Equal("L1: 300 | L2: 200", r["LotListText"]);
    }

    [Fact]
    public void Legacy_multilot_chain_without_gh_code_is_still_labelled_merged()
    {
        var r = PCTP.Shared.Labels.MergedTemLabel.Prepare(Table("FVN-HU:3F2504E0-4F89-11D3-9A0C-0305E82C3301", "A-1-100,B-2-50")).Rows[0];
        Assert.Equal("FCC – TEM GHÉP", r["LabelTitle"]);
        Assert.Equal("A-1: 100 | B-2: 50", r["LotListText"]);
    }

    [Fact]
    public void Single_lot_tem_keeps_normal_title_and_hides_list()
    {
        var r = PCTP.Shared.Labels.MergedTemLabel.Prepare(Table("FVNFG|L1|1", "L1-500")).Rows[0];
        Assert.Equal("FCC – TEM THÙNG MES", r["LabelTitle"]);
        Assert.Equal(string.Empty, Convert.ToString(r["LotListText"]));
        Assert.Equal(string.Empty, Convert.ToString(r["MergedLotCode"]));
    }

    [Fact]
    public void Works_when_optional_columns_are_missing_and_does_not_touch_qr()
    {
        var t = new System.Data.DataTable(); t.Columns.Add("QrPayload", typeof(string)); t.Rows.Add("FVN1|L1|2");
        var p = PCTP.Shared.Labels.MergedTemLabel.Prepare(t);
        Assert.Equal("FVN1|L1|2", p.Rows[0]["QrPayload"]);
        Assert.Equal("FCC – TEM THÙNG MES", p.Rows[0]["LabelTitle"]);
        Assert.False(t.Columns.Contains("LabelTitle")); // bảng gốc không bị sửa
    }
}
