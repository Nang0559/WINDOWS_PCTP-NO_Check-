using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FgCartonSplitAndCombineContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void CartonSplitCreatesRealSealedHandlingUnitsAndKeepsLineageWithoutTouchingTheLedger()
    {
        string sql = Read("290_MES_FgCartonSplitAndLotCombine.sql");
        Assert.Contains("MES.usp_FVN_FgHU_SplitMulti", sql, StringComparison.Ordinal);
        Assert.Contains("N'FVN-HU:'", sql, StringComparison.Ordinal);
        Assert.Contains("'SPLIT_OUT'", sql, StringComparison.Ordinal);
        Assert.Contains("'SPLIT_IN'", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitSplitMerge", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61943", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("InventoryTransaction", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void SplitSourceDeliversOnlyItsEffectiveQuantityAndCombinedCartonsAreHeld()
    {
        string sql = Read("290_MES_FgCartonSplitAndLotCombine.sql");
        Assert.Contains("@ContainerPackedQty=c.PackedQty-ISNULL(", sql, StringComparison.Ordinal);
        Assert.Contains("EventType IN(''SPLIT_OUT'',''MERGE_OUT'')", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61957", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_DeliveryAllocation_FgLotCombineIssue", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void LotCombineIsAVoucherNotAMultiLotHandlingUnit()
    {
        string sql = Read("290_MES_FgCartonSplitAndLotCombine.sql");
        Assert.Contains("MES.FVN_FgLotCombine", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_FgLotCombineLine", sql, StringComparison.Ordinal);
        Assert.Contains("N'FVNF|'", sql, StringComparison.Ordinal);
        Assert.Contains("UX_FVN_FgLotCombine_ActiveLine", sql, StringComparison.Ordinal);
        Assert.Contains("'FIFO_SPLIT'", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void PrintRecordsTheMergeBeforeShowingTheLabelAndOnlyForSessionMode()
    {
        string presenter = Read("PhieuPresenter.session-view.source.cs");
        int record = presenter.IndexOf("FgCartonService.RecordLotCombine(session.DeliverySessionId, selectedRows)", StringComparison.Ordinal);
        int stage = presenter.IndexOf("_c.InPhieuSvc.InGhepLot(", StringComparison.Ordinal);
        Assert.True(record > 0 && stage > record, "Chứng từ ghép phải được ghi nhận trước khi dựng dữ liệu in.");
        Assert.Contains("if (session != null)", presenter, StringComparison.Ordinal);

        string service = Read("FgCartonService.source.cs");
        Assert.Contains("MES.usp_FVN_Delivery_RecordFgLotCombine", service, StringComparison.Ordinal);
        Assert.DoesNotContain("MES.usp_FVN_FgHU_SplitMulti", service, StringComparison.Ordinal);
    }

    [Fact]
    public void SplitFormTreatsAScannedCartonQrAsARealSplitAndNeverSplitsTwice()
    {
        string form = Read("FormTachLotGiaoHang.source.cs");
        Assert.Contains("FgCartonService.IsCartonQr(raw)", form, StringComparison.Ordinal);
        Assert.DoesNotContain("FgCartonService.SplitCarton(", form, StringComparison.Ordinal);
        Assert.Contains("row.SplitQrs == null", form, StringComparison.Ordinal);
        Assert.Contains("SplitKey", form, StringComparison.Ordinal);
    }

    [Fact]
    public void CancellingASessionAlsoVoidsItsOpenCombineDocuments()
    {
        string sql = Read("292_MES_DeliverySessionCancelReleasesFgCombine.sql");
        Assert.Contains("MES.usp_FVN_Delivery_CancelSession", sql, StringComparison.Ordinal);
        Assert.Contains("EXEC MES.usp_FVN_FgLotCombine_ReleaseSession", sql, StringComparison.Ordinal);
        // kết quả của thủ tục nhả phải được nuốt, không chen vào result set của CancelSession
        Assert.Contains("INSERT @FgReleased EXEC", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", sql, StringComparison.Ordinal);
    }
}
