using System.Collections.Generic;
using PCTP.Shared;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>UNIFIED_LABEL_STANDARD §4, §13 #19/#20: registry phân loại QR v3 theo labelCategory, không fallback lot|stt.</summary>
public sealed class QrKindRegistryFvnV3Tests
{
    private static string Qr(string category, string type = FvnLabelCodec.TypeCarton)
    {
        return FvnLabelCodec.Encode(new FvnLabelSnapshot
        {
            LabelId = "00000000-0000-0000-0000-000000000001",
            LabelCategory = category,
            LabelType = type,
            PartNo = "ABC-001",
            Site = "HN",
            Contents = new List<FvnLabelContent> { new FvnLabelContent("LOT-A", 60m, "PCS"), new FvnLabelContent("LOT-B", 40m, "PCS") }
        });
    }

    [Theory]
    [InlineData(FvnLabelCodec.CategoryComponent, QrKind.Component)]
    [InlineData(FvnLabelCodec.CategoryFg, QrKind.FinishedGood)]
    [InlineData(FvnLabelCodec.CategoryWip, QrKind.SemiFinished)]
    public void Classifies_v3_by_label_category(string category, QrKind kind)
    {
        bool legacy;
        Assert.Equal(kind, QrKindRegistry.Classify(Qr(category), out legacy));
        Assert.False(legacy);
    }

    [Fact]
    public void Pallet_type_keeps_its_category_kind()
    {
        Assert.Equal(QrKind.FinishedGood, QrKindRegistry.Classify(Qr(FvnLabelCodec.CategoryFg, FvnLabelCodec.TypePallet)));
    }

    [Theory]
    [InlineData("FVN|%%%")]
    [InlineData("FVN|e30")]
    [InlineData("fvn|e30")]
    public void Broken_v3_envelope_is_unknown_without_fallback(string raw)
    {
        Assert.Equal(QrKind.Unknown, QrKindRegistry.Classify(raw));
    }

    [Fact]
    public void V3_payload_is_never_parsed_as_lot_and_tem()
    {
        Assert.False(QrKindRegistry.TryParseTem(Qr(FvnLabelCodec.CategoryComponent), out _, out _, out _));
        Assert.False(ComponentLabelQr_TryParse(Qr(FvnLabelCodec.CategoryComponent)));
    }

    [Fact]
    public void TryDecodeFvn_returns_every_lot_line()
    {
        Assert.True(QrKindRegistry.TryDecodeFvn(Qr(FvnLabelCodec.CategoryComponent), out var s, out _));
        Assert.Equal(2, s.Contents.Count);
        Assert.Equal(100m, s.TotalQuantity);
    }

    [Fact]
    public void Compact_component_v3_is_classified_as_component()
    {
        var snapshot = new FvnLabelSnapshot
        {
            LabelId = "00000000-0000-0000-0000-000000000001",
            LabelCategory = FvnLabelCodec.CategoryComponent,
            LabelType = FvnLabelCodec.TypeCarton,
            PartNo = "COMP-01", Site = "HN",
            Contents = new List<FvnLabelContent> { new FvnLabelContent("LOT-01", 10m, "PCS") },
            PackageSpecCode = "SPEC-01", PackageSpecVersion = "1"
        };
        string compact = FvnLabelCodec.Encode(snapshot);

        Assert.StartsWith(FvnLabelCodec.CompactComponentPrefix, compact, System.StringComparison.Ordinal);
        Assert.Equal(QrKind.Component, QrKindRegistry.Classify(compact));
        Assert.True(QrKindRegistry.TryDecodeFvn(compact, out var decoded, out _));
        Assert.Equal("LOT-01", decoded.Contents[0].LotNo);
    }

    private static bool ComponentLabelQr_TryParse(string raw)
    {
        string lot; int tem; string error;
        return PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.TryParse(raw, true, out lot, out tem, out error);
    }
}
