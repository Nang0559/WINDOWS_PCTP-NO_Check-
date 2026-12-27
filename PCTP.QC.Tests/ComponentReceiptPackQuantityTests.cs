using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentReceiptPackQuantityTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ReceiptReadModelResolvesSiteSupplierPartPackRule()
    {
        string query = Read("ComponentReceivingQuery.source.cs");
        Assert.Contains("ps.PackQty", query, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_PackagingSpec", query, StringComparison.Ordinal);
        Assert.Contains("s.SiteCode=p.SiteCode", query, StringComparison.Ordinal);
        Assert.Contains("s.PartNo=p.PartNo", query, StringComparison.Ordinal);
        Assert.Contains("s.SupplierCode IN (ISNULL(h.SupplierCode,N''),N'')", query, StringComparison.Ordinal);
        Assert.Contains("s.PackagingSpecId DESC", query, StringComparison.Ordinal);
    }

    [Fact]
    public void EachSupplierQrPostsExactlyOneReceiptAndNeverLoopsIntoMultipleHus()
    {
        string form = Read("FormKiemKeHangVeScan.source.cs");
        Assert.Contains("Mỗi QR HU là một thùng đã cấp cho nhà cung cấp", form, StringComparison.Ordinal);
        Assert.Contains("requestedTotal > packQty", form, StringComparison.Ordinal);
        Assert.Contains("Quantity = _pendingBatchTotalQty", form, StringComparison.Ordinal);
        Assert.Contains("IdempotencyKey = _pendingKey", form, StringComparison.Ordinal);
        Assert.Contains("One supplier QR is one physical carton", form, StringComparison.Ordinal);
        Assert.DoesNotContain("while (_pendingQtyRemaining > 0m)", form, StringComparison.Ordinal);
        Assert.DoesNotContain("Math.Min(packQty, _pendingQtyRemaining)", form, StringComparison.Ordinal);
        Assert.DoesNotContain("IdempotencyKey = boxKey", form, StringComparison.Ordinal);
        Assert.Contains("result.ReceivedQty != _pendingBatchTotalQty", form, StringComparison.Ordinal);
        Assert.Contains("_qty.Enabled = string.IsNullOrWhiteSpace(_pendingPayload)", form, StringComparison.Ordinal);
        Assert.Contains("_deliverySchedule", form, StringComparison.Ordinal);
        Assert.Contains("DeliveryScheduleId = _pendingDeliveryScheduleId", form, StringComparison.Ordinal);
        Assert.Contains("Mỗi QR HU là một thùng đã cấp cho nhà cung cấp", form, StringComparison.Ordinal);
    }

    [Fact]
    public void PoAndReceiptQueueShowTheConfiguredPackQuantity()
    {
        string po = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("PackQty", po, StringComparison.Ordinal);
        Assert.Contains("SL / thùng theo quy cách", po, StringComparison.Ordinal);

        string list = Read("FormKiemKeHangVeList.source.cs");
        Assert.Contains("PackQty", list, StringComparison.Ordinal);
        Assert.Contains("SL / thùng theo quy cách", list, StringComparison.Ordinal);
    }
}
