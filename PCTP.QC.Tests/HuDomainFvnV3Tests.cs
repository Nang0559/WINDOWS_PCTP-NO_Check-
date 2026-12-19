using System.Collections.Generic;
using PCTP.Modules.MesPlanning;
using PCTP.Shared;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>P3: màn hình HU, hint và kiểm tra QR thùng nói đúng một ngôn ngữ — QR FVN v3.</summary>
public sealed class HuDomainFvnV3Tests
{
    private static string Qr(string category)
    {
        return FvnLabelCodec.Encode(new FvnLabelSnapshot
        {
            LabelId = "00000000-0000-0000-0000-000000000002",
            LabelCategory = category,
            LabelType = FvnLabelCodec.TypeCarton,
            PartNo = "ABC-001",
            Site = "HN",
            Contents = new List<FvnLabelContent> { new FvnLabelContent("LOT-A", 60m, "PCS"), new FvnLabelContent("LOT-B", 40m, "PCS") }
        });
    }

    [Fact]
    public void Fg_screen_accepts_fg_v3_and_rejects_component_v3_with_menu_hint()
    {
        var fg = HuDomainProfile.For(HuDomain.FinishedGood);
        string error;
        Assert.True(fg.AcceptsQr(Qr(FvnLabelCodec.CategoryFg), out error));
        Assert.False(fg.AcceptsQr(Qr(FvnLabelCodec.CategoryComponent), out error));
        Assert.Contains(FvnLabelCodec.CategoryComponent, error);
    }

    [Fact]
    public void Component_screen_accepts_component_v3()
    {
        string error;
        Assert.True(HuDomainProfile.For(HuDomain.Component).AcceptsQr(Qr(FvnLabelCodec.CategoryComponent), out error));
    }

    [Fact]
    public void Lot_type_guard_matches_category_and_throws_otherwise()
    {
        HuDomainProfile.RequireQrMatchesLotType(Qr(FvnLabelCodec.CategoryFg), "FG");
        HuDomainProfile.RequireQrMatchesLotType(Qr(FvnLabelCodec.CategoryComponent), "RAW");
        Assert.Throws<System.InvalidOperationException>(() => HuDomainProfile.RequireQrMatchesLotType(Qr(FvnLabelCodec.CategoryComponent), "FG"));
    }

    [Theory]
    [InlineData(HuDomain.FinishedGood)]
    [InlineData(HuDomain.Component)]
    public void Hint_names_v3_and_not_the_old_lot_stt_grammar(HuDomain domain)
    {
        string hint = HuDomainProfile.For(domain).QrHint;
        Assert.Contains("FVN v3", hint);
        Assert.DoesNotContain("LOT|STT", hint);
        Assert.DoesNotContain("FVN-HU", hint);
    }

    [Fact]
    public void Warehouse_voucher_accepts_multi_lot_v3_carton_beyond_old_120_char_limit()
    {
        string qr = Qr(FvnLabelCodec.CategoryComponent);
        Assert.True(qr.Length > 120);
        Assert.True(WarehouseVoucherRules.IsHandlingUnitQr(qr));
        Assert.Equal(FvnLabelCodec.MaxQrLength, WarehouseVoucherRules.MaxQrLength);
    }

    [Fact]
    public void Warehouse_voucher_rejects_broken_v3_envelope()
    {
        Assert.False(WarehouseVoucherRules.IsHandlingUnitQr("FVN|not-base64!"));
    }

    [Fact]
    public void Every_hint_comes_from_one_v3_source()
    {
        Assert.Equal(QrKindRegistry.FormatHintV3(null), WarehouseVoucherRules.QrFormatHint);
        Assert.DoesNotContain("LOT|STT", QrKindRegistry.FormatHint(QrKind.Component));
        Assert.Contains("COMPONENT", QrKindRegistry.FormatHint(QrKind.Component));
    }
}
