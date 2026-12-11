using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class CustomerOrderUploadSeparationContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void CustomerOrderUploadHasItsOwnMenuAndNoLongerLivesOnDeliveryScreens()
    {
        string menu = Read("Main_APP.Menu.upload.source.cs");
        string actionBar = Read("PhieuActionBarControl.upload.source.cs");
        string delivery = Read("HVN_PGH.upload.source.cs");

        Assert.Contains("menuDonHangKhachHang", menu, StringComparison.Ordinal);
        Assert.Contains("SHIPPING.ORDER_UPLOAD", menu, StringComparison.Ordinal);
        Assert.Contains("OpenCustomerOrderUploadCenter", menu, StringComparison.Ordinal);
        Assert.DoesNotContain("Add(\"Upload Đơn Hàng\"", actionBar, StringComparison.Ordinal);
        Assert.Contains("btnUploadMilkrun.Visible = false", delivery, StringComparison.Ordinal);
    }

    [Fact]
    public void UploadAndMaintenanceActionsAreCheckedAtUiAndRepositoryLayers()
    {
        string upload = Read("FRM_UploadMikrun.upload.source.cs");
        string manager = Read("UploadedOrderManagerControl.upload.source.cs");
        string repository = Read("UploadedOrderRepository.upload.source.cs");
        string hub = Read("FormCustomerOrderUploadCenter.source.cs");

        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"CREATE\")", upload, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"EDIT\")", manager, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"DELETE\")", manager, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"CREATE\")", repository, StringComparison.Ordinal);
        Assert.Contains("new FRM_UploadMikrun", hub, StringComparison.Ordinal);
        Assert.Contains("new FRM_UploadGiaoDB", hub, StringComparison.Ordinal);
        Assert.Contains("new FRM_QuanLyDonUpload", hub, StringComparison.Ordinal);
    }
}
