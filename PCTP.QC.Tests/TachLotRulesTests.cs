using System;
using System.Collections.Generic;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Quy tắc thuần của TÁCH LOT / IN LẠI TEM GỐC (thay UF_TACHLOT). LOT mẫu lấy từ TachLotQrParserTests.</summary>
public sealed class TachLotRulesTests
{
    private const string LotBase = "261105007581008217000300";

    private static TachLotSource Source(int qty) =>
        new TachLotSource { LotBase = LotBase, ItemCode = "22600-K58-TC11-M1", NgaySx = "05/11/26", Qty = qty };

    [Theory]
    [InlineData(1, "0001")]
    [InlineData(300, "0300")]
    [InlineData(9999, "9999")]
    public void Suffix_PadsToFourDigits(int qty, string expected) => Assert.Equal(expected, TachLotRules.Suffix(qty));

    [Theory]
    [InlineData(0)]
    [InlineData(10000)]
    [InlineData(-5)]
    public void Suffix_RejectsOutOfRange(int qty) => Assert.Throws<ArgumentOutOfRangeException>(() => TachLotRules.Suffix(qty));

    [Fact]
    public void LotFull_AppendsSuffixToTheBaseLot() =>
        Assert.Equal("2611050075810082170003000300", TachLotRules.LotFull(LotBase, 300));

    [Fact]
    public void SplitQuantities_TwoParts_SecondIsTheRemainder() =>
        Assert.Equal(new[] { 120, 180 }, TachLotRules.SplitQuantities(300, 2, 120, null));

    [Fact]
    public void SplitQuantities_ThreeParts_SecondEditableThirdIsRemainder()
    {
        Assert.Equal(new[] { 100, 150, 50 }, TachLotRules.SplitQuantities(300, 3, 100, 150));
        Assert.Equal(new[] { 100, 200, 0 }, TachLotRules.SplitQuantities(300, 3, 100, null));   // mặc định dồn phần còn lại vào tem 2
        Assert.Equal(new[] { 100, 200, 0 }, TachLotRules.SplitQuantities(300, 3, 100, 999));    // quá số còn lại → kẹp về số còn lại
    }

    [Fact]
    public void SplitQuantities_ReturnsNullWhenFirstPartIsInvalid()
    {
        Assert.Null(TachLotRules.SplitQuantities(300, 2, 301, null));
        Assert.Null(TachLotRules.SplitQuantities(300, 2, -1, null));
        Assert.Null(TachLotRules.SplitQuantities(0, 2, 0, null));
    }

    [Fact]
    public void ValidateSplit_AcceptsOnlyExactPositiveParts()
    {
        Assert.Null(TachLotRules.ValidateSplit(300, new[] { 100, 200 }));
        Assert.Null(TachLotRules.ValidateSplit(300, new[] { 100, 100, 100 }));
        Assert.NotNull(TachLotRules.ValidateSplit(300, new[] { 100, 150 }));        // thiếu
        Assert.NotNull(TachLotRules.ValidateSplit(300, new[] { 200, 200 }));        // thừa
        Assert.NotNull(TachLotRules.ValidateSplit(300, new[] { 300, 0 }));          // tem con 0
        Assert.NotNull(TachLotRules.ValidateSplit(300, new[] { 300 }));             // một phần = không phải tách
        Assert.NotNull(TachLotRules.ValidateSplit(300, new[] { 75, 75, 75, 75 }));  // quá 3 phần
        Assert.NotNull(TachLotRules.ValidateSplit(0, new[] { 1, 1 }));
        Assert.NotNull(TachLotRules.ValidateSplit(10000, new[] { 5000, 5000 }));    // LOT in chỉ có 4 chữ số SL
    }

    [Fact]
    public void BuildSplit_ProducesChildLabelsWithMatchingSuffixAndSourceQty()
    {
        IList<TachLotLine> lines = TachLotRules.BuildSplit(5, Source(300), new[] { 100, 200 });

        Assert.Equal(new[] { 5, 6 }, lines.Select(l => l.Stt).ToArray());
        Assert.Equal(new[] { LotBase + "0100", LotBase + "0200" }, lines.Select(l => l.LotFull).ToArray());
        Assert.All(lines, l =>
        {
            Assert.Equal(LotBase, l.SourceLotNo);
            Assert.Equal(300, l.SourceQty);
            Assert.Equal("22600-K58-TC11-M1", l.PartNo);
            Assert.EndsWith(l.Qty.ToString("D4"), l.LotFull);
        });
        Assert.Equal(300, lines.Sum(l => l.Qty));
    }

    [Fact]
    public void BuildSplit_RefusesWhenPartsDoNotAddUp() =>
        Assert.Throws<InvalidOperationException>(() => TachLotRules.BuildSplit(1, Source(300), new[] { 100, 100 }));

    [Fact]
    public void BuildReprint_KeepsLotAndQuantityOfTheOriginalLabel()
    {
        IList<TachLotLine> lines = TachLotRules.BuildReprint(1, Source(300));

        TachLotLine only = Assert.Single(lines);
        Assert.Equal(LotBase + "0300", only.LotFull);
        Assert.Equal(300, only.Qty);
        Assert.Equal(300, only.SourceQty);
    }

    [Fact]
    public void BuildReprint_RefusesQuantityTheLotSuffixCannotRepresent()
    {
        Assert.Throws<InvalidOperationException>(() => TachLotRules.BuildReprint(1, Source(0)));
        Assert.Throws<InvalidOperationException>(() => TachLotRules.BuildReprint(1, Source(10000)));
    }

    [Fact]
    public void Build_RequiresLotAndItem()
    {
        Assert.Throws<InvalidOperationException>(() =>
            TachLotRules.BuildReprint(1, new TachLotSource { LotBase = " ", ItemCode = "X", Qty = 5 }));
        Assert.Throws<InvalidOperationException>(() =>
            TachLotRules.BuildReprint(1, new TachLotSource { LotBase = LotBase, ItemCode = "", Qty = 5 }));
    }
}
