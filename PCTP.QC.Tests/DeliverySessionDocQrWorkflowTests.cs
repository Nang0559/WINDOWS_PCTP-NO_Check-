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
    public void Customer_code_resolves_through_the_ifs_sales_part_layers()
    {
        DataTable t = Lines();
        Add(t, 1, "ORDER-CODE", "28130-KWW-7403-HTVG", 300, 0);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "28130-KWW-7403-HTVG", "28130KWW7403", 100m, out id, out error,
            (code, factory) => code == "28130KWW7403" && factory == "28130-KWW-7403-HTVG"));
        Assert.Equal(1, id);
        Assert.False(DeliverySessionLineResolver.TryPick(t, "28130-KWW-7403-HTVG", "7403", 100m, out id, out error, (c, f) => false));
        Assert.Contains("ORDER-CODE", error);
    }

    [Fact]
    public void Customer_code_ignores_hyphens_and_spaces_like_the_sql_check()
    {
        DataTable t = Lines();
        Add(t, 1, "28130-KWW-7403", "F-A", 300, 0);
        long id; string error;
        Assert.True(DeliverySessionLineResolver.TryPick(t, "F-A", "28130KWW 7403", null, out id, out error));
    }

    [Fact]
    public void Rejected_pair_keeps_the_fcc_label_on_the_grid()
    {
        var buffer = new DeliveryScanPairBuffer();
        buffer.Offer(DeliveryScanKind.Fcc, "FCC");
        buffer.Offer(DeliveryScanKind.Customer, "WRONG");
        buffer.RejectCustomer();
        Assert.Equal("FCC", buffer.Fcc);
        Assert.Null(buffer.Customer);
    }

    [Fact]
    public void Scan_grid_shows_what_was_read_on_both_labels()
    {
        var grid = new DataTable();
        foreach (string c in new[] { "QRFCC", "QRKH", "LOTFCC", "MAHANGFCC", "LOTHVN", "MAHANGHVN", "STATUS" }) grid.Columns.Add(c, typeof(string));
        grid.Columns.Add("SLTEMFCC", typeof(int));
        grid.Columns.Add("SLTEMHVN", typeof(int));
        DataRow r = grid.NewRow();
        r["QRFCC"] = "2611280351720090160015590100:28130-KWW-7403-HTVG:28/11/2026:100";
        r["QRKH"] = "26121106004582:28130KWW 7403:28130KWW 7403  \nzzz;100;3c4;";
        r["STATUS"] = "ALLOCATED";
        grid.Rows.Add(r);
        DeliveryScanGridEnricher.Apply(grid, PCTP.Modules.GiaoHangKhach.Configuration.DefaultCustomerLabelSpec.Create(false, true));
        Assert.Equal("2611280351720090160015590100", r["LOTFCC"]);
        Assert.Equal("26121106004582", r["LOTHVN"]);
        Assert.Equal("28130KWW7403", r["MAHANGHVN"]);
        Assert.Equal(100, r["SLTEMHVN"]);
        Assert.Equal("OK", r["STATUS"]);
    }

    [Fact]
    public void Migration_176_adds_the_three_layer_check_without_rewriting_the_scan_procedure()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "176_MesDeliveryScanThreeTier.source.sql"));
        Assert.Contains("OBJECT_DEFINITION", sql);
        Assert.Contains("fn_FVN_DeliveryPartCheck", sql);
        Assert.Contains("CustomerQrPayload", sql);
        Assert.DoesNotContain("ComparePart", sql);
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
