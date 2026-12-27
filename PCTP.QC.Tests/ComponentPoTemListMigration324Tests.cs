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
    public void PoScreenPrintsPreIssuedHuLabelsForSupplierBeforeReceipt()
    {
        string source = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("In bộ tem thùng gửi nhà cung cấp (16 tem/A4)", source, StringComparison.Ordinal);
        Assert.Contains("public static string PrintSupplierSet", source, StringComparison.Ordinal);
        Assert.Contains("service.GetLabels(purchaseOrderId, false)", source, StringComparison.Ordinal);
        Assert.Contains("ComponentPoLabelSheet.Print(owner, labels", source, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.EnsureLabelIdentityForPrint(qr)", source, StringComparison.Ordinal);
        Assert.Contains("In lại tem thùng (sau nhận hàng)", source, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration325PreIssuesSameQrAsOpenAwaitingReceiptHuAndDoesNotPostStock()
    {
        string sql = Read("325_MES_ComponentHU_PreIssueAtPoRelease.sql");
        Assert.Contains("MES.tr_FVN_ComponentLot_PreIssueHU", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_ComponentLot_EnsurePreIssueHU", sql, StringComparison.Ordinal);
        Assert.Contains("c.QrPayload", sql, StringComparison.Ordinal);
        Assert.Contains("'OPEN'", sql, StringComparison.Ordinal);
        Assert.Contains("'AWAITING_RECEIPT'", sql, StringComparison.Ordinal);
        Assert.Contains("PackedQty", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='325'", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_PCTP_PostStockMovement", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", sql, StringComparison.Ordinal);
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
        Assert.Contains("bool allowLegacyUnknown = rows.Where(x => x.Item3).All(x => x.Item4)", hu, StringComparison.Ordinal);
        Assert.Contains("disposition = SelectPreviousLabelDisposition(owner, allowLegacyUnknown)", hu, StringComparison.Ordinal);
        string po = Read("ComponentPoStatus.source.cs");
        // A missing journal row is not proof that an old label was printed; keep it in the unprinted/unknown bucket.
        Assert.Contains("SUM(CASE WHEN p.PrintStatus='PRINTED' THEN 0 ELSE 1 END) AS UnprintedHuCount", po, StringComparison.Ordinal);
        Assert.Contains("SELECT TOP (1) hp.PrintStatus", po, StringComparison.Ordinal);
        Assert.Contains("FROM MES.FVN_HandlingUnitLabelPrint hp", po, StringComparison.Ordinal);
        Assert.Contains("WHERE hp.HandlingUnitId=hu.HandlingUnitId", po, StringComparison.Ordinal);
        Assert.DoesNotContain("'LEGACY_PRINTED'", po, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_ComponentLotLabelHistory", po, StringComparison.Ordinal);
    }
}
