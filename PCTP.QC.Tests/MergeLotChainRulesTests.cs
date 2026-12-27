using System;
using System.IO;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Tem ghép LOT của Giao hàng chỉ còn một đường thủ công: phiên giao (MES) → KIỂM TRA GHÉP LOT → IN GHÉP LOT.
/// Đường đó phải giữ các kiểm tra mà form độc lập đã ngừng từng có (chuỗi LOT-SL, LOT trùng, giới hạn QR, YMVN cùng Gear).
/// </summary>
public sealed class MergeLotChainRulesTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Parse_SplitsLotAndQty_UsingTheLastDash()
    {
        var tokens = MergeLotChainRules.Parse("2610051A0001-30, 2610051A0002-20");
        Assert.Equal(new[] { "2610051A0001", "2610051A0002" }, tokens.Select(t => t.Lot).ToArray());
        Assert.Equal(new[] { 30, 20 }, tokens.Select(t => t.Qty).ToArray());
        var dashed = MergeLotChainRules.Parse("AB-C-5,X-1")[0];
        Assert.Equal("AB-C", dashed.Lot);
        Assert.Equal(5, dashed.Qty);
    }

    [Theory]
    [InlineData("LOT1")]
    [InlineData("LOT1-")]
    [InlineData("-5")]
    [InlineData("LOT1-0")]
    [InlineData("LOT1-abc")]
    [InlineData("LOT1--5x")]
    public void Parse_RejectsTokensWithoutAPositiveQty(string chain)
    {
        Assert.Throws<FormatException>(() => MergeLotChainRules.Parse(chain));
    }

    [Fact]
    public void Validate_NeedsTwoDistinctLots()
    {
        Assert.Equal(2, MergeLotChainRules.Validate("22105-K0R-V001", "A-10,B-20").Count);
        Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.Validate("22105-K0R-V001", "A-10"));
        Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.Validate("22105-K0R-V001", "A-10,a-20"));
        Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.Validate("", "A-10,B-20"));
    }

    [Fact]
    public void Validate_StopsChainsThatWouldTruncateTheQr()
    {
        string part = "22105-K0R-V001";
        // 9 mục x 28 ký tự + 8 dấu phẩy = 260 ký tự: chuỗi còn trong giới hạn 600 nhưng QR (thêm mã, ngày, SL) vượt 256.
        string chain = string.Join(",", Enumerable.Range(1, 9).Select(i => "2610051A000" + i + "XXXXXXXXXXXX-100"));
        var ex = Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.Validate(part, chain));
        Assert.Contains("QR", ex.Message);
        string longChain = string.Join(",", Enumerable.Range(1, 80).Select(i => "LOT" + i.ToString("D4") + "-1"));   // 799 ký tự
        Assert.Contains("600", Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.Validate(part, longChain)).Message);
    }

    [Fact]
    public void CommonGear_RequiresTheSameGearAcrossLots()
    {
        var tokens = MergeLotChainRules.Parse("L1-10,L2-20");
        Assert.Equal(3, MergeLotChainRules.CommonGear("P", tokens, lot => "3"));
        var ex = Assert.Throws<InvalidOperationException>(() =>
            MergeLotChainRules.CommonGear("P", tokens, lot => lot == "L1" ? "3" : "4"));
        Assert.Contains("cùng Gear", ex.Message);
        Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.CommonGear("P", tokens, lot => "A"));
        Assert.Throws<InvalidOperationException>(() => MergeLotChainRules.CommonGear("P", tokens, lot => ""));
    }

    [Fact]
    public void ManualCombineForm_GoesThroughMesDocumentAndNeverTheLegacyScanPath()
    {
        string form = Read("FormGhepLotThuCong.source.cs");
        Assert.Contains("FgManualCombineService.Run", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge", form, StringComparison.Ordinal);
        foreach (string legacy in new[] { "SQLPROVIDER", "XoaVaInsertTmpLotGhep", "STOCKTP", "SqlRepository" })
            Assert.DoesNotContain(legacy, form, StringComparison.Ordinal);
    }

    [Fact]
    public void InGhepLot_ValidatesBeforeRecordingAndPrintsThroughTheYmvnAwareBuilder()
    {
        string presenter = Read("PhieuPresenter.ghepLot.source.cs");
        int start = presenter.IndexOf("private void OnInGhepLot", StringComparison.Ordinal);
        int end = presenter.IndexOf("private void OnInTachLot", StringComparison.Ordinal);
        Assert.True(start > 0 && end > start);
        string body = presenter.Substring(start, end - start);

        int check = body.IndexOf("FgDeliveryHuPlanner.Problem", StringComparison.Ordinal);
        int execute = body.IndexOf("FgDeliveryHuMergeService.ExecuteLine", StringComparison.Ordinal);
        Assert.True(check > 0 && execute > check,
            "HU plan validation must complete before the merge operation is executed.");

        string service = Read("FgDeliveryHuMergeService.source.cs");
        int draft = service.IndexOf("HandlingUnitOperationService.DraftMerge(", StringComparison.Ordinal);
        int labelData = service.IndexOf("HuLabelData.ForCartons(site, merge.OutputQrs)", draft, StringComparison.Ordinal);
        int print = service.IndexOf("HuOperationPrintFlow.PrintAndPost(site, merge, template, labelData", labelData, StringComparison.Ordinal);
        int record = service.IndexOf("MES.usp_FVN_Delivery_RecordHuMerge", print, StringComparison.Ordinal);
        Assert.True(draft >= 0 && labelData > draft && print > labelData && record > print);

        string huLabelData = Read("HuLabelData.source.cs");
        Assert.Contains("c2.LotNo", huLabelData, StringComparison.Ordinal);
        Assert.Contains("c2.Quantity", huLabelData, StringComparison.Ordinal);
        Assert.Contains("ORDER BY c2.MaterialLotId", huLabelData, StringComparison.Ordinal);
    }
}
