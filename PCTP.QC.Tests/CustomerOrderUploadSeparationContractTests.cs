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
        string upload = Read("FRM_UploadMikrun.source.cs");
        string manager = Read("UploadedOrderManagerControl.source.cs");
        string repository = Read("UploadedOrderRepository.source.cs");
        string hub = Read("FormCustomerOrderUploadCenter.source.cs");

        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"CREATE\")", upload, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"EDIT\")", manager, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"DELETE\")", manager, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD\", \"CREATE\")", repository, StringComparison.Ordinal);
        Assert.Contains("new FRM_UploadMikrun", hub, StringComparison.Ordinal);
        Assert.Contains("new FRM_UploadGiaoDB", hub, StringComparison.Ordinal);
        Assert.Contains("new FRM_QuanLyDonUpload", hub, StringComparison.Ordinal);
    }

    [Fact]
    public void CustomerOrderGroupHasThreeMenuItemsEachWithItsOwnPermission()
    {
        string menu = Read("Main_APP.Menu.upload.source.cs");

        Assert.Contains("\"menuUploadDonHangKhachHang\"", menu, StringComparison.Ordinal);
        Assert.Contains("\"menuQuanLyDonHangKhachHang\"", menu, StringComparison.Ordinal);
        Assert.Contains("\"menuLichSuUploadDonHang\"", menu, StringComparison.Ordinal);
        Assert.Contains("[\"menuQuanLyDonHangKhachHang\"] = \"SHIPPING.ORDER_MANAGE\"", menu, StringComparison.Ordinal);
        Assert.Contains("[\"menuLichSuUploadDonHang\"] = \"SHIPPING.ORDER_UPLOAD_HISTORY\"", menu, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_MANAGE\", \"VIEW\")", menu, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.Demand(\"SHIPPING.ORDER_UPLOAD_HISTORY\", \"VIEW\")", menu, StringComparison.Ordinal);
    }

    [Fact]
    public void UploadRunsPartRequestImportAndHistoryReadsImportCheck()
    {
        string upload = Read("FRM_UploadMikrun.source.cs");
        string history = Read("FormCustomerOrderImportHistory.source.cs");

        Assert.Contains("MES.usp_FVN_CustomerOrderPartRequest_Import", upload, StringComparison.Ordinal);
        Assert.Contains("AuthorizationGuard.ActorCode", upload, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_CustomerOrderImportCheck", history, StringComparison.Ordinal);
        Assert.Contains("SHIPPING.ORDER_UPLOAD_HISTORY", history, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT", history, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE ", history, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void IssueProcedureAnswersIdempotentReplayBeforeStatusCheck()
    {
        string sql = Read("266_MES_CustomerOrderPartIssueIdempotencyFix.sql");
        int replay = sql.IndexOf("WHERE IdempotencyKey=@IdempotencyKey", StringComparison.Ordinal);
        int status = sql.IndexOf("IF @Status NOT IN('REQUESTED','PARTIAL')", StringComparison.Ordinal);

        Assert.True(replay > 0 && status > 0);
        Assert.True(replay < status, "Idempotency lookup must run before the status check.");
    }

    [Fact]
    public void ReuploadUpsertsInPlaceInsideOneTransactionAndKeepsSourceRowId()
    {
        string upload = Read("FRM_UploadMikrun.source.cs");
        string hub = Read("FormCustomerOrderUploadCenter.source.cs");

        Assert.Contains("UpsertOrderRows(", upload, StringComparison.Ordinal);
        Assert.Contains("BeginTransaction()", upload, StringComparison.Ordinal);
        Assert.Contains("tx.Rollback()", upload, StringComparison.Ordinal);
        Assert.Contains("DATEDIFF(minute,@d,NgayGiao)=0", upload, StringComparison.Ordinal);
        Assert.DoesNotContain("XoaDuLieuCuChuaGiao(_previewDt", upload, StringComparison.Ordinal);
        Assert.Contains("CoSourceRowId(", upload, StringComparison.Ordinal);

        Assert.Contains("FormCustomerIfsMap", hub, StringComparison.Ordinal);
        Assert.Contains("FormDeliveryCustomerProfile", hub, StringComparison.Ordinal);
        Assert.Contains("FormCustomerOrderPartRules", hub, StringComparison.Ordinal);
        Assert.Contains("LoadPartStats(", hub, StringComparison.Ordinal);
    }
}
