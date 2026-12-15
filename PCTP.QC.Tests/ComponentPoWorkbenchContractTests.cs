using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentPoWorkbenchContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void PoDetailHasLinesReceivedLotsAndWorkflowHistoryTabs()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("Dòng PO / kế hoạch nhận", form, StringComparison.Ordinal);
        Assert.Contains("LOT nhận hàng / thùng thực nhận", form, StringComparison.Ordinal);
        Assert.Contains("Lịch sử PO", form, StringComparison.Ordinal);
        Assert.Contains("_po.ListLotReceipts(id)", form, StringComparison.Ordinal);
        Assert.Contains("ReceivedHuQr", form, StringComparison.Ordinal);
        Assert.Contains("PrintStatus", form, StringComparison.Ordinal);
    }

    [Fact]
    public void SelectedPoCanOpenItsOwnReceiptScreenAndRefreshTheSameOrder()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("Nhận hàng PO đã chọn", form, StringComparison.Ordinal);
        Assert.Contains("new FormKiemKeHangVeScan(id, site, poNo, orderDate, createdBy)", form, StringComparison.Ordinal);
        Assert.Contains("status == ComponentPoStatus.Released || status == ComponentPoStatus.PartiallyReceived", form, StringComparison.Ordinal);
        Assert.Contains("LoadPoOrders();", form, StringComparison.Ordinal);
        Assert.Contains("FocusPo(id);", form, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceiptAndHuReadModelIsScopedToTheSelectedPo()
    {
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("DataTable ListLotReceipts(long purchaseOrderId)", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_ComponentReceiptLine", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnit h", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnitLifecycle", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnitLabelPrint", source, StringComparison.Ordinal);
        Assert.Contains("DemandOrderScope(purchaseOrderId, \"VIEW\")", source, StringComparison.Ordinal);
    }

    [Fact]
    public void LotReceiptPackSpecUsesSupplierFromPurchaseOrderHeader()
    {
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId", source, StringComparison.Ordinal);
        Assert.Contains("s.SupplierCode IN (po.SupplierCode,N'')", source, StringComparison.Ordinal);
        Assert.DoesNotContain("s.SupplierCode IN (h.SupplierCode,N'')", source, StringComparison.Ordinal);
    }
}
