using System;
using System.IO;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionLegacyWriteGuardTests
{
    [Fact]
    public void Legacy_write_guard_rejects_a_loaded_session_and_allows_unbound_legacy_flow()
    {
        var session = new DeliverySessionContext(
            Guid.NewGuid(), "SWARM", "HVN-PGH", "MP", new DateTime(2026, 12, 2));

        var error = Assert.Throws<InvalidOperationException>(
            () => LegacyDeliverySessionWriteGuard.DemandAllowed(session, "ConfirmMesDeliveryStock"));

        Assert.Contains(session.DeliverySessionId.ToString("D"), error.Message);
        Assert.Contains("MES Delivery Session", error.Message);
        Assert.Contains("scan/preflight/confirm", error.Message);

        // A non-session legacy order remains allowed; the guard must not change old behavior.
        LegacyDeliverySessionWriteGuard.DemandAllowed(null, "ConfirmMesDeliveryStock");
    }

    [Fact]
    public void Service_wires_the_guard_to_confirm_and_each_reviewed_legacy_writer()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuService.session-view.source.cs"));
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(ConfirmMesDeliveryStock))", source);
        Assert.Equal(2, source.Split(new[] { "DemandLegacyDeliveryWriteAllowed(nameof(ConfirmMesDeliveryStock))" }, StringSplitOptions.None).Length - 1);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(XoaDocQRCode))", source);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(LayLaiLotNo))", source);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(NhapLotThuCong))", source);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(SyncIfsPhieuChoDocQR))", source);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(LuuPhieuSP))", source);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(UploadMilkrunSP))", source);
        Assert.Contains("LatestLoadedDeliverySession = null; _legacyBlockReason = null; _isGiaoDb = true", source);
    }

    [Fact]
    public void Sql_fence_uses_persisted_session_scan_or_reservation_scope()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "147_MES_DeliveryLegacyWriteFence.sql"));
        Assert.Contains("SessionStatus IN('OPEN','PREPARING')", sql);
        Assert.Contains("s.SiteCode=@SiteCode", sql);
        Assert.Contains("s.CustomerNo=@CustomerNo", sql);
        Assert.Contains("s.SessionDate=@SessionDate", sql);
        Assert.Contains("s.DeliveryMode=@DeliveryMode", sql);
        Assert.Contains("MES.FVN_DeliveryScan", sql);
        Assert.Contains("AllocationStatus='ALLOCATED'", sql);
        Assert.Contains("tr_FVN_DeliveryTmpLine_SessionWriteFence", sql);
        Assert.Contains("tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence", sql);
        Assert.Contains("tr_FVN_DocQrCode_SessionWriteFence", sql);
        Assert.Contains("tr_FVN_DocQrCodeDb_SessionWriteFence", sql);
    }
}
