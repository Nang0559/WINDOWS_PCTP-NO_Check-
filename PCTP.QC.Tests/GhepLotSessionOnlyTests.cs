using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// "Kiểm tra ghép LOT" trên màn Phiếu giao hàng chỉ đọc DeliverySession MES. Đường TMP/IFS cũ gọi Usp_Qrcode_gheplot,
/// thủ tục đã bị gỡ (danh sách thủ tục cũ ở migration 118 / 209), nên không còn fallback.
/// </summary>
public sealed class GhepLotSessionOnlyTests
{
    private static string Presenter => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.ghepLot.source.cs")).Replace("\r\n", "\n");

    private static string Body(string src, string startMarker, string endMarker)
    {
        int a = src.IndexOf(startMarker, StringComparison.Ordinal);
        Assert.True(a >= 0, startMarker);
        int b = src.IndexOf(endMarker, a, StringComparison.Ordinal);
        Assert.True(b > a, endMarker);
        return src.Substring(a, b - a);
    }

    [Fact] public void CheckGhepLotNeverCallsTheLegacyTmpIfsPath()
    {
        string body = Body(Presenter, "private void OnKiemTraGhepLot(", "private void OnKiemTraMaNG(");
        Assert.DoesNotContain("LoadGhepLot()", body);
        Assert.DoesNotContain("sessionMode", body);
        Assert.Contains("LoadDeliverySessionGhepLot(session)", body);
        Assert.DoesNotContain("PhieuSvc.LoadGhepLot()", Presenter);   // no other caller in the presenter either
    }

    [Fact] public void WithoutASessionTheUserGetsAClearWarningAndNothingElseRuns()
    {
        string body = Body(Presenter, "private void OnKiemTraGhepLot(", "private void OnKiemTraMaNG(");
        int guard = body.IndexOf("if (session == null)", StringComparison.Ordinal);
        int run = body.IndexOf("_c.RunWithLoading(", StringComparison.Ordinal);
        int warn = body.IndexOf("_v.ShowWarning(NoSessionGhepLotMessage);", StringComparison.Ordinal);
        Assert.True(guard >= 0 && warn > guard && run > warn, "the guard and warning must come before any work");
        Assert.Contains("return;", body.Substring(warn, 120));
        Assert.Contains("DeliverySession", Presenter);
        Assert.Contains("tải đơn hàng", Presenter);
        Assert.Contains("Usp_Qrcode_gheplot", Presenter);          // the message names the retired procedure so support can recognise it
    }

    [Fact] public void BothCheckAndPrintUseTheSameSessionRule()
    {
        string rule = "_c.IsDeliverySessionBound\n                ? (_c.ActiveDeliveryExecutionSession ?? _c.ActiveDeliverySessionView) : null;";
        string check = Body(Presenter, "private void OnKiemTraGhepLot(", "private void OnKiemTraMaNG(");
        string print = Body(Presenter, "private void OnInGhepLot(", "private void InGhepLotThroughHuOperations(");
        Assert.Contains(rule, check);
        Assert.Contains("_c.IsDeliverySessionBound", print);
        Assert.Contains("if (session == null)", print);
        Assert.Contains("InGhepLotThroughHuOperations(session, selectedRows)", print);
        Assert.Contains("Luồng TMPLOTGHEP cũ không được phép in", print);
    }
}
