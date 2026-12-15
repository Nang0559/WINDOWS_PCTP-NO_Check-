using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionWorkbenchContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void DeliverySessionSeparatesItemsAllocationPreflightAndConfirmation()
    {
        string source = Read("DeliverySessionExecutionForm.source.cs");
        Assert.Contains("Mã hàng cần giao", source, StringComparison.Ordinal);
        Assert.Contains("Quét mã thùng / phân bổ FIFO", source, StringComparison.Ordinal);
        Assert.Contains("Danh sách tem / LOT đã phân bổ", source, StringComparison.Ordinal);
        Assert.Contains("Kiểm tra trước khi giao", source, StringComparison.Ordinal);
        Assert.Contains("Xác nhận giao hàng", source, StringComparison.Ordinal);
        Assert.Contains("LoadDeliverySessionScanGrid", source, StringComparison.Ordinal);
        Assert.Contains("LoadDeliverySessionGhepLot", source, StringComparison.Ordinal);
        Assert.Contains("PreflightDeliverySession", source, StringComparison.Ordinal);
        Assert.Contains("ConfirmDeliverySession", source, StringComparison.Ordinal);
        Assert.Contains("_tabs.SelectedIndex = 3", source, StringComparison.Ordinal);
    }

    [Fact]
    public void DeliverySessionStillUsesTheSessionCommandBoundaryAndCanonicalIssuePosting()
    {
        string source = Read("DeliverySessionExecutionForm.source.cs");
        Assert.Contains("ScanDeliverySessionPair", source, StringComparison.Ordinal);
        Assert.Contains("ConfirmDeliverySession(_session", source, StringComparison.Ordinal);
        Assert.Contains("Không thực hiện legacy CapNhapKho", source, StringComparison.Ordinal);
        Assert.Contains("CancelDeliverySession(_session", source, StringComparison.Ordinal);
    }
}
