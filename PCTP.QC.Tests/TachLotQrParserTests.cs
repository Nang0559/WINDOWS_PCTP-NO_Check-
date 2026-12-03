using PCTP.Shared.Helpers;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class TachLotQrParserTests
{
    [Fact]
    public void Lot28CharsWithPaddedQtyTailStripsAllFourDigits()
    {
        // Token V1 gồm LOT20 + counter4 + qty4; QR tách LOT nối thêm qty đệm 4 số.
        var info = QRCodeParser.ParseTachLotQr("2611050075810082170003000300:22600-K58-TC11-M1:05/11/26:300");
        Assert.Equal("261105007581008217000300", info.LotNo);
        Assert.Equal("300", info.SlTemFccRaw);
        // Tem tách 100 nối vào LOT chuẩn, không mang theo counter/qty của tem gốc.
        Assert.Equal("2611050075810082170003000100", info.LotNo + "0100");
    }

    [Fact]
    public void VerifiedPaddedQuantitySuffixIsStrippedWithoutAssumingTokenLength()
    {
        var info = QRCodeParser.ParseTachLotQr("261105007581008217000300300:ITEM:05/11/26:300");
        Assert.Equal(23, info.LotNo.Length);
        Assert.Equal("26110500758100821700030", info.LotNo);
    }
}
