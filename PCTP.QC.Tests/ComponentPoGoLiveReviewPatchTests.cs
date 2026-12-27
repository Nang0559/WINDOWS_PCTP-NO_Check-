using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentPoGoLiveReviewPatchTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void Tab7IsNamedReconciliationBecauseStockPostingHappensAtTab3()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("AddPage(\"Đối soát nhập kho (chỉ đọc)\", BuildStockPage())", form, StringComparison.Ordinal);
        Assert.DoesNotContain("AddPage(\"7. Nhập kho linh kiện", form, StringComparison.Ordinal);
        Assert.Contains("AddPage(\"Nhận hàng thực tế (luồng QR chuẩn)\"", form, StringComparison.Ordinal);
    }

    [Fact]
    public void IssueTabExplainsWholeHuRuleAndSplitFirst()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("TOÀN BỘ số lượng còn lại của thùng", form, StringComparison.Ordinal);
        Assert.Contains("TÁCH THÙNG trước", form, StringComparison.Ordinal);
        Assert.Contains("60060 / 60061", form, StringComparison.Ordinal);
    }

    [Fact]
    public void CorqHuDriftDiagnosticIsReadOnly()
    {
        string sql = Read("CorqComponentHuLifecycleDrift_READONLY.sql");
        Assert.Contains("FVN_CustomerOrderPartRequestIssueLine", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_HandlingUnitLifecycle", sql, StringComparison.Ordinal);
        foreach (string forbidden in new[] { "INSERT MES.", "UPDATE MES.", "DELETE FROM MES.", "EXEC MES.", "DROP TABLE MES." })
            Assert.DoesNotContain(forbidden, sql, StringComparison.OrdinalIgnoreCase);
    }
}
