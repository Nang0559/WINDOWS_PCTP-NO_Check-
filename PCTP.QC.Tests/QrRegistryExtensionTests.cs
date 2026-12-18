using System;
using PCTP.Shared;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class QrRegistryExtensionTests
{
    [Theory]
    [InlineData("FVNG|12345", QrKind.ComponentMergedLabel, true)]
    [InlineData("FVN2|PALLET-01", QrKind.PalletOrProcess, false)]
    public void Classifies_special_legacy_qr_families(string raw, QrKind expected, bool legacy)
    {
        Assert.Equal(expected, QrKindRegistry.Classify(raw, out var isLegacy));
        Assert.Equal(legacy, isLegacy);
    }

    [Fact]
    public void Merged_component_qr_is_not_a_lot_tem()
    {
        Assert.True(QrKindRegistry.IsMergedComponentLabel("FVNG|12345"));
        Assert.False(QrKindRegistry.IsMergedComponentLabel("FVNG|0"));
        Assert.False(QrKindRegistry.TryParseTem("FVNG|12345", out _, out _, out _));
        Assert.Equal(new[] { "FVNG|" }, QrKindRegistry.AcceptedPrefixes(QrKind.ComponentMergedLabel));
    }

    [Fact]
    public void Fvn2_pallet_and_process_shapes_are_parsed_separately()
    {
        Assert.True(QrKindRegistry.TryParsePalletNo("FVN2|PALLET-01", out var pallet));
        Assert.Equal("PALLET-01", pallet);
        Assert.True(QrKindRegistry.TryParseProcessLabel("FVN2|L00012|LOT-A|OP20", out var label, out var lot, out var op));
        Assert.Equal(("L00012", "LOT-A", "OP20"), (label, lot, op));
        Assert.False(QrKindRegistry.TryParseTem("FVN2|L00012|LOT-A|OP20", out _, out _, out _));
    }

    [Fact]
    public void FG_and_WIP_cannot_silently_emit_canonical_prefix_before_switch()
    {
        QrKindRegistry.EmitCanonicalPrefixes = false;
        QrKindRegistry.ApplyEmitState(null);
        try
        {
            Assert.Throws<InvalidOperationException>(() => QrKindRegistry.FormatTem(QrKind.FinishedGood, "LOT-A", 1));
            Assert.Throws<InvalidOperationException>(() => QrKindRegistry.FormatTem(QrKind.SemiFinished, "LOT-A", 1));
            Assert.Equal("FVN1|LOT-A|1", QrKindRegistry.FormatTem(QrKind.Component, "LOT-A", 1));
        }
        finally
        {
            QrKindRegistry.EmitCanonicalPrefixes = false;
            QrKindRegistry.ApplyEmitState(null);
        }
    }

    [Fact]
    public void Legacy_fg_guid_and_new_fg_tem_are_both_supported()
    {
        Assert.True(QrKindRegistry.TryParseHandlingUnitQr(
            "FVN-HU:3F2504E0-4F89-11D3-9A0C-0305E82C3301", out _, out _, out var uid));
        Assert.NotEqual(Guid.Empty, uid);
        Assert.False(QrKindRegistry.TryParseHandlingUnitQr("FVN-HU:not-a-guid", out _, out _, out _));
        Assert.True(QrKindRegistry.TryParseHandlingUnitQr("FVNFG|LOT-A|12", out var lot, out var no, out _));
        Assert.Equal("LOT-A", lot);
        Assert.Equal(12, no);
    }
}
