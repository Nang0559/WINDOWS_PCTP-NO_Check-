using System;
using System.Collections.Generic;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Acceptance UNIFIED_LABEL_STANDARD.md §13 #22 (nội dung tem in khớp payload) ở tầng bảng dữ liệu của report in tem.</summary>
public sealed class FvnLabelPrintTableTests
{
    private const string Ulid = "01JQ8X7K2M9ABCDEF012345678";

    private static FvnLabelSnapshot Snap(string type, params FvnLabelContent[] lots) => new FvnLabelSnapshot
    {
        LabelId = Ulid, LabelCategory = "FG", LabelType = type, PartNo = "ABC-001", Site = "VN2W",
        Contents = new List<FvnLabelContent>(lots)
    };

    [Fact]
    public void Multi_lot_carton_row_lists_every_lot_in_order_with_total()
    {
        var t = FvnLabelPrintTable.Build(Snap("CARTON",
            new FvnLabelContent("26A12001-A", 60m, "PCS"), new FvnLabelContent("26A12001-B", 40m, "PCS")));

        Assert.Single(t.Rows);
        var r = t.Rows[0];
        Assert.Equal("FVN - CARTON", r[FvnLabelPrintTable.ColTitle]);
        Assert.Equal(Ulid, r[FvnLabelPrintTable.ColLabelId]);
        Assert.Equal("ABC-001", r[FvnLabelPrintTable.ColPartNo]);
        Assert.Equal("VN2W", r[FvnLabelPrintTable.ColSite]);
        Assert.Equal("26A12001-A  60 PCS" + Environment.NewLine + "26A12001-B  40 PCS", r[FvnLabelPrintTable.ColLotLinesText]);
        Assert.True((bool)r[FvnLabelPrintTable.ColShowTotal]);
        Assert.Equal("100 PCS", r[FvnLabelPrintTable.ColTotalText]);
    }

    [Fact]
    public void Single_lot_row_has_one_line_and_hides_total()
    {
        var t = FvnLabelPrintTable.Build(Snap("CARTON", new FvnLabelContent("26A12001", 100m, "PCS")));
        var r = t.Rows[0];
        Assert.Equal("26A12001  100 PCS", r[FvnLabelPrintTable.ColLotLinesText]);
        Assert.False((bool)r[FvnLabelPrintTable.ColShowTotal]);
    }

    [Fact]
    public void Mixed_uom_row_never_prints_a_fake_total()
    {
        var t = FvnLabelPrintTable.Build(Snap("PALLET",
            new FvnLabelContent("L1", 10m, "PCS"), new FvnLabelContent("L2", 5m, "KG")));
        var r = t.Rows[0];
        Assert.Equal("FVN - PALLET", r[FvnLabelPrintTable.ColTitle]);
        Assert.False((bool)r[FvnLabelPrintTable.ColShowTotal]);
        Assert.Equal(string.Empty, r[FvnLabelPrintTable.ColTotalText]);
    }

    [Fact]
    public void QrPayload_column_decodes_back_to_the_printed_snapshot()
    {
        var t = FvnLabelPrintTable.Build(Snap("CARTON",
            new FvnLabelContent("A", 1000m, "PCS"), new FvnLabelContent("B", 12.5m, "PCS")));
        string qr = (string)t.Rows[0][FvnLabelPrintTable.ColQrPayload];
        Assert.True(FvnLabelCodec.TryDecode(qr, out var s, out var err), err);
        Assert.Equal(2, s.Contents.Count);
        Assert.Equal(1000m, s.Contents[0].Quantity);
        Assert.Equal(12.5m, s.Contents[1].Quantity);
        // Chữ in có phân cách nghìn cho người đọc; QR vẫn là số thuần.
        Assert.Contains("1,000 PCS", (string)t.Rows[0][FvnLabelPrintTable.ColLotLinesText]);
    }

    [Fact]
    public void BuildFromQr_reprint_keeps_labelId_and_payload_byte_for_byte()
    {
        string qr = FvnLabelCodec.Encode(Snap("CARTON", new FvnLabelContent("A", 60m, "PCS"), new FvnLabelContent("B", 40m, "PCS")));
        var t = FvnLabelPrintTable.BuildFromQr(new[] { qr, qr });
        Assert.Equal(2, t.Rows.Count);
        foreach (System.Data.DataRow r in t.Rows)
        {
            Assert.Equal(qr, (string)r[FvnLabelPrintTable.ColQrPayload]);
            Assert.Equal(Ulid, (string)r[FvnLabelPrintTable.ColLabelId]);
        }
    }

    [Theory]
    [InlineData("FVN1|261207A0021A02E3|1")]
    [InlineData("FVNFG|ABC")]
    [InlineData("FVN-HU:00000000-0000-0000-0000-000000000001")]
    [InlineData("FVN|LOT|1")]
    public void BuildFromQr_rejects_legacy_grammar(string legacy)
    {
        var ex = Assert.Throws<InvalidOperationException>(() => FvnLabelPrintTable.BuildFromQr(new[] { legacy }));
        Assert.Contains("QR #1", ex.Message);
    }

    [Fact]
    public void Build_rejects_empty_input_and_invalid_snapshot()
    {
        Assert.Throws<ArgumentException>(() => FvnLabelPrintTable.Build(new List<FvnLabelSnapshot>()));
        Assert.Throws<InvalidOperationException>(() => FvnLabelPrintTable.Build(Snap("CARTON",
            new FvnLabelContent("A", 1m, "PCS"), new FvnLabelContent("A", 2m, "PCS")))); // LOT lặp trong contents
    }

    [Fact]
    public void JoinLotLines_uses_two_spaces_between_lot_and_quantity()
    {
        string text = FvnLabelPrintTable.JoinLotLines(new List<FvnLabelPrintLine>
        {
            new FvnLabelPrintLine { LotNo = "L1", QuantityText = "5 PCS" }
        });
        Assert.Equal("L1  5 PCS", text);
    }
}
