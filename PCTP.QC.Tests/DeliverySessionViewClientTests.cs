using System;
using System.Data;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionViewClientTests
{
    private static readonly Guid SessionId = Guid.Parse("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee");

    [Fact]
    public void Rejects_session_that_has_no_real_order_lines_even_if_header_row_exists()
    {
        var table = HeaderTable();
        DataRow row = table.NewRow();
        FillHeader(row);
        row["DeliverySessionLineId"] = DBNull.Value;
        table.Rows.Add(row);

        var client = new DeliverySessionViewClient(new FakeSource(table));
        Assert.Throws<InvalidOperationException>(() => client.Load(Context()));
    }

    [Fact]
    public void Rejects_session_from_another_site()
    {
        var table = OneLine();
        table.Rows[0]["SiteCode"] = "VN2W";

        var client = new DeliverySessionViewClient(new FakeSource(table));
        InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() => client.Load(Context()));
        Assert.Contains("Site khác", ex.Message);
    }

    [Fact]
    public void Rejects_mp_sp_mismatch()
    {
        var table = OneLine();
        table.Rows[0]["DeliveryMode"] = "SP";

        var client = new DeliverySessionViewClient(new FakeSource(table));
        InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() => client.Load(Context()));
        Assert.Contains("MP/SP", ex.Message);
    }

    [Fact]
    public void Returns_read_model_when_session_identity_and_line_are_valid()
    {
        var table = OneLine();
        var client = new DeliverySessionViewClient(new FakeSource(table));

        Assert.Same(table, client.Load(Context()));
    }

    private static DeliverySessionContext Context()
        => new DeliverySessionContext(SessionId, "SWARM", "100001", "MP", new DateTime(2026, 12, 1));

    private static DataTable HeaderTable()
    {
        var table = new DataTable();
        table.Columns.Add("DeliverySessionId", typeof(string));
        table.Columns.Add("SiteCode", typeof(string));
        table.Columns.Add("CustomerNo", typeof(string));
        table.Columns.Add("DeliveryMode", typeof(string));
        table.Columns.Add("SessionDate", typeof(DateTime));
        table.Columns.Add("DeliverySessionLineId", typeof(long));
        return table;
    }

    private static DataTable OneLine()
    {
        var table = HeaderTable();
        DataRow row = table.NewRow();
        FillHeader(row);
        row["DeliverySessionLineId"] = 1L;
        table.Rows.Add(row);
        return table;
    }

    private static void FillHeader(DataRow row)
    {
        row["DeliverySessionId"] = SessionId.ToString("D");
        row["SiteCode"] = "SWARM";
        row["CustomerNo"] = "100001";
        row["DeliveryMode"] = "MP";
        row["SessionDate"] = new DateTime(2026, 12, 1);
    }

    private sealed class FakeSource : IDeliverySessionReadModelSource
    {
        private readonly DataTable _table;
        public FakeSource(DataTable table) => _table = table;
        public DataTable LoadReadModel(Guid deliverySessionId)
        {
            Assert.Equal(SessionId, deliverySessionId);
            return _table;
        }
    }
}
