using System;
using System.Collections.Generic;
using System.Text;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Acceptance UNIFIED_LABEL_STANDARD.md §13: #1, #3, #19, #20, #22 cho QR FVN v3 với contents[].</summary>
public sealed class FvnLabelCodecTests
{
    private const string Ulid = "01JQ8X7K2M9ABCDEF012345678";

    private static FvnLabelSnapshot OneLot() => new FvnLabelSnapshot
    {
        LabelId = Ulid, LabelCategory = "COMPONENT", LabelType = "CARTON", PartNo = "ABC-001", Site = "HN",
        Contents = new List<FvnLabelContent> { new FvnLabelContent("26A12001", 100m, "PCS") }
    };

    private static FvnLabelSnapshot TwoLots() => new FvnLabelSnapshot
    {
        LabelId = Ulid, LabelCategory = "FG", LabelType = "CARTON", PartNo = "ABC-001", Site = "HN",
        Contents = new List<FvnLabelContent>
        {
            new FvnLabelContent("26A12001-A", 60m, "PCS"),
            new FvnLabelContent("26A12001-B", 40m, "PCS")
        }
    };

    private static string Wrap(string json) =>
        FvnLabelCodec.Prefix + FvnLabelCodec.Base64UrlEncode(new UTF8Encoding(false).GetBytes(json));

    private const string Head = "{\"schema\":\"FVN\",\"version\":3,\"labelId\":\"" + Ulid + "\",\"labelCategory\":\"COMPONENT\",\"labelType\":\"CARTON\",\"partNo\":\"P1\",\"site\":\"HN\"";

    [Fact]
    public void Acceptance1_one_lot_roundtrip_has_single_content_element()
    {
        string qr = FvnLabelCodec.Encode(OneLot());
        Assert.StartsWith("FVN|", qr);
        Assert.True(FvnLabelCodec.TryDecode(qr, out var s, out var err), err);
        Assert.Single(s.Contents);
        Assert.Equal("26A12001", s.Contents[0].LotNo);
        Assert.Equal(100m, s.Contents[0].Quantity);
        Assert.Equal("PCS", s.Contents[0].Uom);
        Assert.Equal("HN", s.Site);
        Assert.Equal("ABC-001", s.PartNo);
    }

    [Fact]
    public void Compact_component_po_qr_roundtrips_and_stays_under_120_characters()
    {
        var s = OneLot();
        s.LabelId = "3f2504e0-4f89-11d3-9a0c-0305e82c3301";
        s.PartNo = "COMP-100060-23226-KVB-9002";
        s.Contents[0].LotNo = "261220ABCDE12345";
        s.PackageSpecCode = "COMP-100060-23226-KVB-9002";
        s.PackageSpecVersion = "2026-01";

        string qr = FvnLabelCodec.Encode(s);

        Assert.StartsWith(FvnLabelCodec.CompactComponentPrefix, qr, StringComparison.Ordinal);
        Assert.True(qr.Length <= 120, "Compact test case should remain within the 120-character target.");
        Assert.DoesNotContain(s.PackageSpecCode, qr, StringComparison.Ordinal);
        Assert.True(FvnLabelCodec.TryDecode(qr, out var decoded, out var error), error);
        Assert.Equal(s.LabelId, decoded.LabelId);
        Assert.Equal(s.PartNo, decoded.PartNo);
        Assert.Equal(s.Site, decoded.Site);
        Assert.Equal(s.Contents[0].LotNo, decoded.Contents[0].LotNo);
        Assert.Equal(s.Contents[0].Quantity, decoded.Contents[0].Quantity);
        Assert.Equal(s.Contents[0].Uom, decoded.Contents[0].Uom);
        Assert.Null(decoded.PackageSpecCode); // Spec snapshot remains in DB; it is intentionally omitted from the scan payload.
    }

    [Fact]
    public void Legacy_fvn_json_payload_remains_readable_after_compact_cutover()
    {
        string legacy = Wrap("{\"schema\":\"FVN\",\"version\":3,\"labelId\":\"" + Ulid + "\",\"labelCategory\":\"COMPONENT\",\"labelType\":\"CARTON\",\"partNo\":\"ABC-001\",\"site\":\"HN\",\"contents\":[{\"lotNo\":\"26A12001\",\"quantity\":100,\"uom\":\"PCS\"}]}");
        Assert.StartsWith(FvnLabelCodec.Prefix, legacy, StringComparison.Ordinal);
        Assert.True(FvnLabelCodec.TryDecode(legacy, out var decoded, out var error), error);
        Assert.Equal("26A12001", decoded.Contents[0].LotNo);
    }

    [Fact]
    public void Acceptance1_multi_lot_roundtrip_keeps_each_lot_and_order()
    {
        string qr = FvnLabelCodec.Encode(TwoLots());
        Assert.True(FvnLabelCodec.TryDecode(qr, out var s, out var err), err);
        Assert.Equal(2, s.Contents.Count);
        Assert.Equal("26A12001-A", s.Contents[0].LotNo); Assert.Equal(60m, s.Contents[0].Quantity);
        Assert.Equal("26A12001-B", s.Contents[1].LotNo); Assert.Equal(40m, s.Contents[1].Quantity);
        Assert.Equal(100m, s.TotalQuantity);
    }

    [Fact]
    public void Payload_has_no_hu_level_lotNo_quantity_uom()
    {
        string qr = FvnLabelCodec.Encode(TwoLots());
        FvnLabelCodec.TryBase64UrlDecode(qr.Substring(4), out var bytes);
        var json = Encoding.UTF8.GetString(bytes);
        Assert.Contains("\"contents\":[", json);
        Assert.StartsWith("{\"schema\":\"FVN\",\"version\":3,", json);
        Assert.DoesNotContain("\"uom\":\"PCS\",\"site\"", json);
    }

    [Fact]
    public void TotalQuantity_is_null_for_mixed_uom()
    {
        var s = TwoLots();
        s.Contents[1].Uom = "KG";
        Assert.Null(s.TotalQuantity);
    }

    [Fact]
    public void Encode_rejects_empty_contents_duplicate_lot_and_bad_quantity()
    {
        var s = OneLot(); s.Contents.Clear();
        Assert.Throws<ArgumentException>(() => FvnLabelCodec.Encode(s));

        s = TwoLots(); s.Contents[1].LotNo = s.Contents[0].LotNo;
        Assert.Throws<ArgumentException>(() => FvnLabelCodec.Encode(s));

        s = OneLot(); s.Contents[0].Quantity = 0m;
        Assert.Throws<ArgumentException>(() => FvnLabelCodec.Encode(s));

        s = OneLot(); s.Contents[0].Quantity = 1.23456m;
        Assert.Throws<ArgumentException>(() => FvnLabelCodec.Encode(s));
    }

    [Theory]
    [InlineData("FVN1|LOT|1")]
    [InlineData("FVNFG|abc")]
    [InlineData("FVN-HU:3f2504e0-4f89-11d3-9a0c-0305e82c3301")]
    [InlineData("FVN2|PALLET-1")]
    [InlineData("FVNG|12")]
    [InlineData("FVN|LOT-A|1")]
    [InlineData("")]
    public void Acceptance19_legacy_and_unknown_prefixes_are_rejected(string raw)
    {
        Assert.False(FvnLabelCodec.TryDecode(raw, out var s, out var err));
        Assert.Null(s);
        Assert.False(string.IsNullOrEmpty(err));
    }

    [Fact]
    public void Acceptance19_wrong_schema_or_version_rejected()
    {
        string c = ",\"contents\":[{\"lotNo\":\"L\",\"quantity\":1,\"uom\":\"PCS\"}]}";
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head.Replace("\"version\":3", "\"version\":2") + c), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head.Replace("\"version\":3", "\"version\":\"3\"") + c), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head.Replace("\"schema\":\"FVN\"", "\"schema\":\"FVN2\"") + c), out _, out _));
    }

    [Fact]
    public void Old_single_lot_root_fields_are_rejected_with_clear_error()
    {
        string json = Head + ",\"lotNo\":\"L\",\"quantity\":1,\"uom\":\"PCS\"}";
        Assert.False(FvnLabelCodec.TryDecode(Wrap(json), out _, out var err));
        Assert.Contains("contents", err);
    }

    [Fact]
    public void Contents_missing_empty_nonarray_or_unknown_field_rejected()
    {
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + "}"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + ",\"contents\":[]}"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + ",\"contents\":{\"lotNo\":\"L\",\"quantity\":1,\"uom\":\"PCS\"}}"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + ",\"contents\":[{\"lotNo\":\"L\",\"quantity\":1,\"uom\":\"PCS\",\"x\":1}]}"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + ",\"contents\":[{\"lotNo\":\"L\",\"quantity\":1}]}"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + ",\"contents\":[1]}"), out _, out _));
    }

    [Fact]
    public void Acceptance20_malformed_and_invalid_values_rejected()
    {
        string c(string q) => ",\"contents\":[{\"lotNo\":\"L\",\"quantity\":" + q + ",\"uom\":\"PCS\"}]}";
        Assert.False(FvnLabelCodec.TryDecode(FvnLabelCodec.Prefix + "!!!", out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(FvnLabelCodec.Prefix + FvnLabelCodec.Base64UrlEncode(new byte[] { 1, 2, 3 }), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap("{not json"), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + c("\"1\"")), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + c("0")), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + c("-5")), out _, out _));
        Assert.False(FvnLabelCodec.TryDecode(Wrap(Head + c("1.23456")), out _, out _));
        Assert.True(FvnLabelCodec.TryDecode(Wrap(Head + c("12.5")), out var s, out var err), err);
        Assert.Equal(12.5m, s.Contents[0].Quantity);
    }

    [Fact]
    public void Duplicate_lot_in_contents_rejected_on_decode()
    {
        string json = Head + ",\"contents\":[{\"lotNo\":\"L\",\"quantity\":1,\"uom\":\"PCS\"},{\"lotNo\":\"L\",\"quantity\":2,\"uom\":\"PCS\"}]}";
        Assert.False(FvnLabelCodec.TryDecode(Wrap(json), out _, out _));
    }

    [Fact]
    public void Qr_over_max_length_is_rejected_on_encode()
    {
        var s = OneLot();
        s.Contents.Clear();
        for (int i = 0; i < FvnLabelCodec.MaxContents; i++)
            s.Contents.Add(new FvnLabelContent("LOT-" + new string('X', 100) + i, 1m, "PCS"));
        Assert.Throws<ArgumentException>(() => FvnLabelCodec.Encode(s));
    }

    [Fact]
    public void Optional_issuedAt_and_package_spec_survive_roundtrip()
    {
        var s = TwoLots();
        s.IssuedAtUtc = new DateTime(2026, 12, 19, 10, 15, 0, DateTimeKind.Utc);
        s.PackageSpecCode = "SPEC-1"; s.PackageSpecVersion = "3";
        Assert.True(FvnLabelCodec.TryDecode(FvnLabelCodec.Encode(s), out var d, out var err), err);
        Assert.Equal(s.IssuedAtUtc, d.IssuedAtUtc);
        Assert.Equal("SPEC-1", d.PackageSpecCode);
        Assert.Equal("3", d.PackageSpecVersion);
        Assert.Equal(2, d.Contents.Count);
    }

    [Fact]
    public void Acceptance22_print_model_one_lot_has_single_line_and_no_total()
    {
        var m = FvnLabelPrintModel.FromSnapshot(OneLot());
        Assert.Equal("FVN - CARTON", m.Title);
        Assert.Single(m.Lines);
        Assert.Equal("100 PCS", m.Lines[0].QuantityText);
        Assert.False(m.ShowTotal);
        Assert.True(m.MatchesQr(out var err), err);
    }

    [Fact]
    public void Acceptance22_print_model_multi_lot_prints_each_lot_and_total()
    {
        var m = FvnLabelPrintModel.FromSnapshot(TwoLots());
        Assert.Equal(2, m.Lines.Count);
        Assert.Equal("26A12001-A", m.Lines[0].LotNo); Assert.Equal("60 PCS", m.Lines[0].QuantityText);
        Assert.Equal("26A12001-B", m.Lines[1].LotNo); Assert.Equal("40 PCS", m.Lines[1].QuantityText);
        Assert.Equal("100 PCS", m.TotalText);
        Assert.True(m.ShowTotal);
        Assert.True(m.MatchesQr(out var err), err);
    }

    [Fact]
    public void Acceptance22_print_model_mixed_uom_has_no_fake_total()
    {
        var s = TwoLots(); s.Contents[1].Uom = "KG";
        var m = FvnLabelPrintModel.FromSnapshot(s);
        Assert.Null(m.TotalText);
        Assert.False(m.ShowTotal);
        Assert.True(m.MatchesQr(out var err), err);
    }

    [Fact]
    public void Acceptance22_print_model_formats_thousands_for_readers_but_qr_stays_plain()
    {
        var s = OneLot(); s.Contents[0].Quantity = 1000m; s.LabelType = "PALLET";
        var m = FvnLabelPrintModel.FromSnapshot(s);
        Assert.Equal("FVN - PALLET", m.Title);
        Assert.Equal("1,000 PCS", m.Lines[0].QuantityText);
        Assert.True(FvnLabelCodec.TryDecode(m.QrText, out var d, out _));
        Assert.Equal(1000m, d.Contents[0].Quantity);
    }
}
