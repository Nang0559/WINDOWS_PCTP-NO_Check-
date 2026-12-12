using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Đối soát yêu cầu CORQ phải chạy ở mọi nơi làm đổi dòng đơn, không chỉ ở màn Upload:
/// Quản lý đơn (lưu), và Giao hàng (đánh dấu IsDelivered). Kiểm tra bằng đọc mã nguồn vì các lớp này phụ thuộc SQL / DevExpress.
/// </summary>
public sealed class CustomerOrderPartReconcileContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Reconciler_CallsImportProcedure_NeverThrows_AndCoalescesBackgroundRuns()
    {
        string src = Read("CustomerOrderPartReconciler.source.cs");

        Assert.Contains("MES.usp_FVN_CustomerOrderPartRequest_Import", src, StringComparison.Ordinal);
        Assert.Contains("catch (Exception ex)", src, StringComparison.Ordinal);
        Assert.Contains("s.Pending = true", src, StringComparison.Ordinal);          // yêu cầu đến khi đang chạy chỉ đặt cờ
        Assert.Contains("ThreadPool.QueueUserWorkItem", src, StringComparison.Ordinal);
        Assert.Contains("SafeActor()", src, StringComparison.Ordinal);               // actor lấy ở luồng giao diện
        Assert.DoesNotContain("throw ", src.Replace("THROW", ""), StringComparison.Ordinal);
    }

    [Fact]
    public void Reconciler_ActionCodesMatchTheUploadForm()
    {
        string reconciler = Read("CustomerOrderPartReconciler.source.cs");
        string upload = Read("FRM_UploadMikrun.source.cs");
        foreach (string code in new[] { "NO_RULE", "CODE_NOT_FOUND", "MULTIPLE_STOCK_PART", "QTY_CONVERSION", "CHANGE_BLOCKED", "ORPHAN_BLOCKED" })
        {
            Assert.Contains("\"" + code + "\"", reconciler, StringComparison.Ordinal);
            Assert.Contains("\"" + code + "\"", upload, StringComparison.Ordinal);
        }
    }

    [Fact]
    public void OrderManager_ReconcilesAfterEverySave_AndCallersPassTheCustomer()
    {
        string manager = Read("FRM_QuanLyDonUpload.source.cs");
        string hub = Read("FormCustomerOrderUploadCenter.source.cs");
        string upload = Read("FRM_UploadMikrun.source.cs");

        Assert.Contains("_ctrl.DaLuu += (s, e) =>", manager, StringComparison.Ordinal);
        Assert.Contains("ReconcilePartRequests();", manager, StringComparison.Ordinal);
        Assert.Contains("CustomerOrderPartReconciler.Run(", manager, StringComparison.Ordinal);
        Assert.Contains("cfg.CustomerNo)", hub, StringComparison.Ordinal);
        Assert.Contains("_cfg.CustomerNo)", upload, StringComparison.Ordinal);
    }

    [Fact]
    public void DeliveryCommit_QueuesReconcile_AfterTheTransaction_ForBothMarkingPaths()
    {
        string repo = Read("PhieuKhoRepository.source.cs");

        // Đánh dấu giao chỉ tính khi UPDATE thật sự đổi dòng (> 0).
        Assert.Equal(2, Regex.Matches(repo, @"DanhDauDaGiao\(key, _cfg\) > 0").Count);
        string call = "if (daDanhDauDon) NotifyPartRequestsAfterDelivery();";
        Assert.Equal(2, Regex.Matches(repo, Regex.Escape(call)).Count);
        int at = 0;
        for (int i = 0; i < 2; i++)
        {
            at = repo.IndexOf(call, at, StringComparison.Ordinal);
            // Gọi SAU khi commit / rollback xong (ngay trước thông báo tồn đổi), không nằm trong try của giao dịch.
            Assert.Contains("StockChangedNotifier.RaiseStockChanged", repo.Substring(at, 200), StringComparison.Ordinal);
            Assert.DoesNotContain("Uow.Commit()", repo.Substring(at, 200), StringComparison.Ordinal);
            at += call.Length;
        }
        Assert.Contains("RequestBackground(", repo, StringComparison.Ordinal);
    }

    [Fact]
    public void DeliveryReadinessDiagnostic_IsReadOnly()
    {
        string sql = Read("CorqDeliveryReadiness.sql");

        foreach (string forbidden in new[] { "INSERT ", "UPDATE ", "DELETE ", "ALTER ", "TRUNCATE ", "EXEC " })
            Assert.DoesNotContain(forbidden, sql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("FVN_SlotLot", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_InventoryBalance", sql, StringComparison.Ordinal);
    }
}
