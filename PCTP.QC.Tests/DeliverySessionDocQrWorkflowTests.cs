using System;
using System.Data;
using System.IO;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Màn hình đọc QR cũ chạy trên MES Delivery Session: dòng đơn được suy ra từ cặp tem.</summary>
public sealed class DeliverySessionDocQrWorkflowTests
{
    private static DataTable Lines()
    {
        var t = new DataTable();
        t.Columns.Add("DeliverySessionLineId", typeof(long));
        t.Columns.Add("CustomerPartNo", typeof(string));
        t.Columns.Add("FactoryPartNo", typeof(string));
        t.Columns.Add("RequiredQty", typeof(decimal));
        t.Columns.Add("AllocatedQty", typeof(decimal));
        t.Columns.Add("ShippedQty", typeof(decimal));
        t.Columns.Add("LineStatus", typeof(string));
        t.Columns.Add("DeliveryHour", typeof(string));
        t.Columns.Add("DueAt", typeof(DateTime));
        return t;
    }

    private static void Add(DataTable t, long id, string customer, string factory, decimal required, decimal allocated,
        string status = "OPEN", string hour = "'06'", DateTime? due = null)
    {
        DataRow r = t.NewRow();
        r["DeliverySessionLineId"] = id; r["CustomerPartNo"] = customer; r["FactoryPartNo"] = factory;
        r["RequiredQty"] = required; r["AllocatedQty"] = allocated; r["ShippedQty"] = 0m;
        r["LineStatus"] = status; r["DeliveryHour"] = hour;
        r["DueAt"] = due.HasValue ? (object)due.Value : DBNull.Value;
        t.Rows.Add(r);
    }

    [Fact]
    public void Picks_line_matching_fcc_and_customer_part()
    {
        DataTable t = Lines();
        Add(t, 1, "23010K2CVJ30M1", "23010-K2C-VJ30-M1-HTVG", 300, 0);
        Add(t, 2, "22102K2SN000", "22102-K2S-N000", 300, 0);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "23010-k2c-vj30-m1-htvg", "23010 K2C VJ30M1", 5m, out id, out error));
        Assert.Equal(1, id);
        Assert.Null(error);
    }

    [Fact]
    public void Skips_full_line_and_uses_next_line_of_same_part()
    {
        DataTable t = Lines();
        Add(t, 1, "A", "F-A", 100, 100);
        Add(t, 2, "A", "F-A", 100, 0);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", "A", 5m, out id, out error));
        Assert.Equal(2, id);
    }

    [Fact]
    public void Orders_by_due_date_then_hour_then_line_id()
    {
        DataTable t = Lines();
        Add(t, 10, "A", "F-A", 100, 0, hour: "'07'", due: new DateTime(2026, 12, 3, 7, 0, 0));
        Add(t, 11, "A", "F-A", 100, 0, hour: "'06'", due: new DateTime(2026, 12, 3, 6, 0, 0));
        Add(t, 12, "A", "F-A", 100, 0, hour: "'05'", due: null);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", "A", null, out id, out error));
        Assert.Equal(11, id);
    }

    [Fact]
    public void Ignores_lines_that_are_not_open_allocated_or_partial()
    {
        DataTable t = Lines();
        Add(t, 1, "A", "F-A", 100, 0, status: "CLOSED");
        Add(t, 2, "A", "F-A", 100, 0, status: "PARTIAL");
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", "A", null, out id, out error));
        Assert.Equal(2, id);
    }

    [Fact]
    public void Empty_customer_part_skips_customer_check_for_handling_unit_labels()
    {
        DataTable t = Lines();
        Add(t, 1, "A", "F-A", 100, 0);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", null, null, out id, out error));
        Assert.Equal(1, id);
    }

    [Fact]
    public void Reports_which_part_failed_to_match()
    {
        DataTable t = Lines();
        Add(t, 1, "A", "F-A", 100, 0);
        long id; string error;

        Assert.False(DeliverySessionLineResolver.TryPick(t, "F-ZZ", "A", null, out id, out error));
        Assert.Contains("F-ZZ", error);
        Assert.Contains("FCC", error);

        Assert.False(DeliverySessionLineResolver.TryPick(t, "F-A", "WRONG", null, out id, out error));
        Assert.Contains("WRONG", error);
        Assert.Contains("khách", error);
    }

    [Fact]
    public void Rejects_when_no_line_has_enough_remaining_quantity()
    {
        DataTable t = Lines();
        Add(t, 1, "A", "F-A", 100, 98);
        long id; string error;
        Assert.False(DeliverySessionLineResolver.TryPick(t, "F-A", "A", 5m, out id, out error));
        Assert.Contains("không còn đủ", error);
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", "A", 2m, out id, out error));
        Assert.Equal(1, id);
    }

    [Fact]
    public void Empty_session_has_a_clear_error()
    {
        long id; string error;
        Assert.False(DeliverySessionLineResolver.TryPick(Lines(), "F-A", "A", null, out id, out error));
        Assert.Contains("chưa có dòng đơn", error);
    }

    [Fact]
    public void Workflow_uses_session_commands_only_never_legacy_docqr_or_cap_nhap_kho()
    {
        string wf = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "SessionDocQrWorkflow.source.cs"));
        Assert.Contains("ClassifyDeliveryScan", wf);
        Assert.Contains("DeliveryScanPairBuffer", wf);
        Assert.Contains("ScanDeliverySessionPairAuto", wf);
        Assert.Contains("LoadDeliverySessionScanGrid", wf);
        Assert.Contains("PreflightDeliverySession", wf);
        Assert.Contains("ConfirmDeliverySession", wf);
        Assert.Contains("CancelDeliverySession", wf);
        Assert.DoesNotContain("QrSvc", wf);              // không đụng DOCQRCODE/TMP legacy
        Assert.DoesNotContain("CapNhapKho", wf);
        Assert.DoesNotContain("XoaToanBo()", wf);

        string phieu = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("_c.SessionDocQr.Complete()", phieu);
        Assert.Contains("_c.ResolveDeliveryExecutionSession = ResolveExecutionSession", phieu);
    }
}
