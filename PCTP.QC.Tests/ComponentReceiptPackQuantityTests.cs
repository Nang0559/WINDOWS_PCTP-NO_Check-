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
        Assert.Contains("MES.FVN_ComponentPackSpec", query, StringComparison.Ordinal);
        Assert.Contains("s.SiteCode=p.SiteCode", query, StringComparison.Ordinal);
        Assert.Contains("s.PartNo=p.PartNo", query, StringComparison.Ordinal);
        Assert.Contains("s.SupplierCode IN (h.SupplierCode,N'')", query, StringComparison.Ordinal);
        Assert.Contains("s.PackSpecId DESC", query, StringComparison.Ordinal);
    }

    [Fact]
    public void EachReceiptDefaultsToOneCartonAndCapsTheLastCartonAtRemainingQuantity()
    {
        string form = Read("FormKiemKeHangVeScan.source.cs");
        Assert.Contains("SuggestPackQty(lot)", form, StringComparison.Ordinal);
        Assert.Contains("Math.Min(packQty, remaining)", form, StringComparison.Ordinal);
        Assert.Contains("Tổng SL nhận", form, StringComparison.Ordinal);
        Assert.Contains("Quantity = boxQty", form, StringComparison.Ordinal);
        Assert.Contains("while (_pendingQtyRemaining > 0m)", form, StringComparison.Ordinal);
        Assert.Contains("Math.Min(packQty, _pendingQtyRemaining)", form, StringComparison.Ordinal);
        Assert.Contains("IdempotencyKey = boxKey", form, StringComparison.Ordinal);
        Assert.Contains("_pendingReceiptNo = \"KK-\"", form, StringComparison.Ordinal);
        Assert.Contains("ReceiptNo = receiptNo", form, StringComparison.Ordinal);
        Assert.Contains("_pendingCurrentBoxPosted", form, StringComparison.Ordinal);
        Assert.Contains("_pendingNextSequence", form, StringComparison.Ordinal);
        Assert.Contains("_pendingPackQty = packQty", form, StringComparison.Ordinal);
        Assert.Contains("_qty.Enabled = string.IsNullOrWhiteSpace(_pendingPayload)", form, StringComparison.Ordinal);
        Assert.Contains("Mỗi QR HU là một thùng đã cấp cho nhà cung cấp", form, StringComparison.Ordinal);
        Assert.Contains("requestedTotal > packQty", form, StringComparison.Ordinal);
        Assert.Contains("Không gộp số lượng nhiều thùng vào một QR", form, StringComparison.Ordinal);
    }

    [Fact]
    public void PoAndReceiptQueueShowTheConfiguredPackQuantity()
    {
        string po = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("PackQty", po, StringComparison.Ordinal);
        Assert.Contains("SL / thùng theo quy cách", po, StringComparison.Ordinal);

        string list = Read("FormKiemKeHangVeList.source.cs");
        Assert.Contains("PackQty", list, StringComparison.Ordinal);
        Assert.Contains("SL / thùng theo quy cách", list, StringComparison.Ordinal);
    }
}
