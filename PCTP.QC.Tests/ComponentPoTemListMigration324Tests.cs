using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Migration 324 + nút in lại tem: danh sách tem của PO phải hiện QR HU thực, không tạo tem trước khi nhận hàng.</summary>
public sealed class ComponentPoTemListMigration324Tests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private const string File324 = "324_MES_ComponentPoTemListShowsHuQr.sql";

    [Fact]
    public void TemListViewKeepsOldColumnsAndAddsHuIdentity()
    {
        string sql = Read(File324);
        Assert.Contains("ALTER VIEW MES.vw_FVN_UiComponentPoLot", sql, StringComparison.Ordinal);
        foreach (string column in new[] { "lot.LotNo", "lot.PartNo", "lot.LotIssueDate", "lot.IssuedQty", "lot.ReceivedQty", "lot.Status" })
            Assert.Contains(column, sql, StringComparison.Ordinal);
        Assert.Contains("h.QrPayload AS ReceivedHuQr", sql, StringComparison.Ordinal);
        Assert.Contains("h.ContainerCode", sql, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_ComponentReceiptLine rl", sql, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnitLabelPrint lp", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void LayoutGetsQrColumnNextToLotAndMigrationIsAdditiveAndIdempotent()
    {
        string sql = Read(File324);
        Assert.Contains("('ReceivedHuQr',      N'Mã định danh tem / QR HU', 2, 320", sql, StringComparison.Ordinal);
        Assert.Contains("NOT EXISTS(SELECT 1 FROM MES.FVN_UiScreenColumn c", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='324'", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("DELETE ", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("DROP ", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_ComponentLot", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void PoScreenOffersReprintOnlyAfterReceiptNeverPreReceiptPrint()
    {
        string source = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("In lại tem thùng HU (sau nhận hàng)", source, StringComparison.Ordinal);
        Assert.Contains("new PCTP.Modules.KhoLinhKien.UI.FormComponentHuLabelReprint(new[] { site }, initialQr)", source, StringComparison.Ordinal);
        Assert.Contains("chưa có thùng HU thực nhận", source, StringComparison.Ordinal);
        int create = source.IndexOf("public static IList<UiScreenAction> Create()", StringComparison.Ordinal);
        int step = source.IndexOf("private static UiScreenAction ReprintAfterReceiptStep()", StringComparison.Ordinal);
        Assert.True(create > 0 && step > create);
        string body = source.Substring(create, step - create);
        Assert.DoesNotContain("ComponentPoLabelFlow", body, StringComparison.Ordinal);
        Assert.DoesNotContain("ComponentPalletLabelFlow", body, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentConsoleHasSingleMenuEntryAndPoDetailTabsFillTheForm()
    {
        string shell = Read("Main_APP.source.cs");
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.DoesNotContain("menuMesComponentConsole", shell, StringComparison.Ordinal);
        Assert.DoesNotContain("menuMesComponentConsole", menu, StringComparison.Ordinal);
        Assert.Contains("\"menuKhoLinhKien\", \"Điều hành linh kiện MES (PO / Nhận hàng / Thùng / Tồn kho)\"", menu, StringComparison.Ordinal);
        string detail = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("_tabs.Dock = DockStyle.Fill;", detail, StringComparison.Ordinal);
    }

    [Fact]
    public void HuReprintFallsBackToReprintForLegacyPrintedLabelsAndListShowsLegacyStatus()
    {
        string printer = Read("ComponentTemLabelPrinter.source.cs");
        int a = printer.IndexOf("private static bool PrintHandlingUnitLabels(", StringComparison.Ordinal);
        int b = printer.IndexOf("private static void Complete(", StringComparison.Ordinal);
        Assert.True(a > 0 && b > a);
        string hu = printer.Substring(a, b - a);
        Assert.Contains("bool forceReprint = false", hu, StringComparison.Ordinal);
        Assert.Contains("catch (SqlException ex) when (!forceReprint && ex.Number == 59629)", hu, StringComparison.Ordinal);
        Assert.Contains("PrintHandlingUnitLabels(owner, labels, title, true)", hu, StringComparison.Ordinal);
        Assert.Contains("forceReprint ? \"LEGACY_UNKNOWN\" : \"REMOVED\"", hu, StringComparison.Ordinal);
        string po = Read("ComponentPoStatus.source.cs");
        Assert.Contains("'LEGACY_PRINTED'", po, StringComparison.Ordinal);
        Assert.Contains("FVN_ComponentLotLabelHistory x", po, StringComparison.Ordinal);
    }
}
