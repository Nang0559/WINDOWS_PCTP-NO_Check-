using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionRuntimeCutoverContractTests
{
    [Fact]
    public void Load_service_invokes_session_coordinator_and_never_guesses_code_equivalence()
    {
        string loader = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuLoadService.session-load.source.cs"));
        Assert.Contains("_sessionCoordinator.Create(", loader);
        Assert.Contains("result.DeliverySession = session", loader);
        string presenter = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("LatestLoadedDeliverySession", presenter);
        Assert.Contains("never fall back to a hostname TMP", presenter);
        Assert.Contains("else if (!_c.IsMayBanQR)", presenter);
        Assert.Contains("_sessionCoordinator.LoadReadModel(session)", loader);
        Assert.Contains("result.IsQr", loader);
        Assert.Contains("context.SuppressDeliverySessionCreation", loader);

        string coordinator = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionLoadCoordinator.source.cs"));
        Assert.Contains("_partResolver.Resolve(siteCode, customerNo, customerPart)", coordinator);
        Assert.Contains("if (!resolution.IsUsable)", coordinator);
        Assert.Contains("resolution.CatalogNo", coordinator);
        Assert.Contains("resolution.StockPartNo", coordinator);
        Assert.Contains("_repository.RequireCustomerProfile(siteCode, customerNo, mode, sourceCode)", coordinator);
    }

    [Fact]
    public void Changing_date_hour_type_or_plant_drops_stale_session_and_creates_a_new_one()
    {
        string ctx = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "HVNPresenterContext.qrlock.source.cs"));
        int load = ctx.IndexOf("internal void LoadPhieuHienTai()", StringComparison.Ordinal);
        int drop = ctx.IndexOf("DropDeliverySessionBinding();", load, StringComparison.Ordinal);
        int sticky = ctx.IndexOf("if (ActiveDeliverySessionView != null)\n            {", load, StringComparison.Ordinal);
        if (sticky < 0) sticky = ctx.IndexOf("if (ActiveDeliverySessionView != null)\r\n            {", load, StringComparison.Ordinal);
        Assert.True(load >= 0 && drop > load && sticky > drop,
            "Session cũ phải bị bỏ (đổi ngày/giờ/MP-SP/nhà máy) TRƯỚC nhánh sticky để nạp bình thường sinh session mới.");
        Assert.Contains("SessionViewScopeChanged()", ctx);
        Assert.Contains("CaptureSessionViewScope", ctx);
    }

    [Fact]
    public void Context_changes_are_queued_not_dropped_and_print_staging_is_keyed_by_session()
    {
        string presenter = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("_c.RunWithLoadingLatest(() =>", presenter);
        Assert.Contains("session.DeliverySessionId.ToString(\"N\")", presenter);
        string ctx = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "HVNPresenterContext.qrlock.source.cs"));
        Assert.Contains("internal void RunWithLoadingLatest(", ctx);
        Assert.Contains("_pendingLoading", ctx);
        string coordinator = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionLoadCoordinator.source.cs"));
        Assert.Contains("CleanupEmptySessions(", coordinator);
        Assert.Contains("\"OPEN\"", coordinator);
    }

    [Fact]
    public void Finishing_a_session_drops_the_dead_binding_and_reloads()
    {
        string ctx = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "HVNPresenterContext.qrlock.source.cs"));
        Assert.Contains("internal void EndSessionAndReload()", ctx);
        Assert.Contains("SessionDocQr.IsActive) && SessionViewScopeChanged()", ctx);
    }

    [Fact]
    public void Session_picker_replaces_guid_entry_and_execution_calls_session_commands()
    {
        string picker = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionPickerForm.source.cs"));
        Assert.Contains("DeliverySessionId", picker);
        Assert.Contains("DeliverySessionSelection", picker);

        string execution = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionExecutionForm.source.cs"));
        Assert.Contains("ScanDeliverySession", execution);
        Assert.Contains("PreflightDeliverySession", execution);
        Assert.Contains("ConfirmDeliverySession", execution);
        Assert.Contains("Không thực hiện legacy CapNhapKho", execution);

        string presenter = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("ListDeliverySessions", presenter);
        Assert.Contains("PromptDeliverySession(sessions)", presenter);
        Assert.Contains("SuppressNextDeliverySessionCreation()", presenter);
        string legacyScanner = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DocQrPresenter.session-execution.source.cs"));
        // Màn hình đọc QR cũ chạy trên session: scan / xóa / hủy đi qua SessionDocQrWorkflow, không ghi DOCQR legacy.
        Assert.Contains("if (_c.IsMesSessionExecutionMode)", legacyScanner);
        Assert.Contains("_c.SessionDocQr.HandleScan(rawQr)", legacyScanner);
        Assert.Contains("_c.SessionDocQr.RemoveFocusedRow()", legacyScanner);
        Assert.Contains("_c.SessionDocQr.CancelAll()", legacyScanner);
        string qrBar = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuActionBarControl.session-execution.source.cs"));
        Assert.Contains("MES Session Scan / Confirm", qrBar);
        // Màn hình đọc QR (ConfigureDocQr) không còn nút MES Session thừa: DOC QRCODE tự gắn session.
        int docQrBarStart = qrBar.IndexOf("public void ConfigureDocQr()", StringComparison.Ordinal);
        int docQrBarEnd = qrBar.IndexOf("public void ConfigureGiaoDb()", docQrBarStart, StringComparison.Ordinal);
        Assert.DoesNotContain("MES Session Scan / Confirm", TestSourceText.CsCode(qrBar).Substring(docQrBarStart, docQrBarEnd - docQrBarStart));
        Assert.Contains("SelectExecutionSession(executionSessions, isSp)", presenter);
        Assert.DoesNotContain("_c.OpenDeliverySessionExecution();", legacyScanner);   // DOC QRCODE không mở form modal nữa
        Assert.Contains("_c.SessionDocQr.Open();", legacyScanner);
        Assert.Contains("IsSessionOpenForCurrentHour(executionSessions, execution.DeliverySessionId, isSp)", presenter);
        string workflowSource = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "SessionDocQrWorkflow.source.cs"));
        Assert.Contains("LeaveToPhieu(", workflowSource);          // Hoàn Thành luôn cho quay về Phiếu giao hàng
        Assert.Contains("CancelDeliverySession", workflowSource);  // chọn nhả tồn khi chưa xác nhận giao
        string coordinatorSource = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionLoadCoordinator.source.cs"));
        Assert.Contains("TryResume(", coordinatorSource);
        Assert.Contains("TryResume(", File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuLoadService.session-load.source.cs")));

        string phieuService = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuService.session-view.source.cs"));
        Assert.Contains("DemandShippingSite(\"CONFIRM\")", phieuService);
        Assert.Contains("ScanAndAllocate", phieuService);
        Assert.Contains("Preflight(session)", phieuService);
        Assert.Contains("Confirm(session, actor)", phieuService);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(\"TakeMesDeliveryLots\")", phieuService);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(\"CapNhapKho\")", phieuService);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(nameof(ConfirmMesDeliveryStock))", phieuService);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(\"CapNhapKhoYMVN\")", phieuService);
        Assert.Contains("DemandLegacyDeliveryWriteAllowed(\"HoanThanhYMVN\")", phieuService);
        Assert.Contains("LegacyDeliverySessionWriteGuard.DemandAllowed(LatestLoadedDeliverySession, operation)", phieuService);
        string legacyGuard = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "LegacyDeliverySessionWriteGuard.source.cs"));
        Assert.Contains("Hãy thực hiện scan/preflight/confirm qua MES Delivery Session", legacyGuard);
    }

    [Fact]
    public void Session_picker_migration_is_scoped_and_uses_independent_line_scan_aggregates()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "145_MES_DeliverySessionPicker.sql"));
        Assert.Contains("@SiteCode", sql);
        Assert.Contains("@CustomerNo", sql);
        Assert.Contains("@SessionDate", sql);
        Assert.Contains("@DeliveryMode", sql);
        Assert.Contains("OUTER APPLY", sql);
        Assert.Contains("SessionStatus IN('OPEN','PREPARING')", sql);
        string profileGuard = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "146_MES_DeliverySessionCreateProfileGuard.sql"));
        Assert.Contains("MES.vFVN_DeliveryCustomerProfile_Active", profileGuard);
        Assert.Contains("OrderSource=@OrderSource", profileGuard);
        Assert.Contains("session creation bị từ chối", profileGuard);
    }
}
