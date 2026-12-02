using System;
using System.Data;
using System.IO;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionViewGridMapperTests
{
    [Fact]
    public void Maps_session_read_model_to_legacy_grid_columns_and_exposes_shortage_qr_lot_location()
    {
        DataTable source = CreateReadModel();
        DataRow row = source.NewRow();
        row["DeliverySessionLineId"] = 42L;
        row["DeliveryHour"] = "08";
        row["OrderSource"] = "IFS";
        row["CustomerPartNo"] = "CUS-01";
        row["FactoryPartNo"] = "FACT-01";
        row["CatalogNo"] = "CAT-01";
        row["Description"] = "Part description";
        row["Uom"] = "PCS";
        row["RequiredQty"] = 10m;
        row["AllocatedQty"] = 6m;
        row["ShippedQty"] = 2m;
        row["ScannedQty"] = 6m;
        row["QrCount"] = 2;
        row["LotNo"] = "LOT-A, LOT-B";
        row["LocationNo"] = "A-01, A-02";
        row["SourceLineKey"] = "PO:100:1";
        row["LineStatus"] = "PARTIAL";
        source.Rows.Add(row);

        DataTable mapped = SessionViewGridMapper.Map(source);

        Assert.Equal(1, mapped.Rows.Count);
        Assert.Equal("CUS-01", mapped.Rows[0]["MAHANG"]);
        Assert.Equal("08", mapped.Rows[0]["GIOGIAO"]);
        Assert.Equal(10m, mapped.Rows[0]["SOLUONG"]);
        Assert.Equal("LOT-A, LOT-B", mapped.Rows[0]["LOT"]);
        Assert.Equal("CHƯA ĐỦ LOT", mapped.Rows[0]["STATUS"]);
        Assert.Equal("OK", mapped.Rows[0]["STATUSDOC"]);
        Assert.Equal(4m, mapped.Rows[0]["SHORTAGE_QTY"]);
        Assert.Equal(2, mapped.Rows[0]["QR_COUNT"]);
        Assert.Equal("A-01, A-02", mapped.Rows[0]["LOCATION_NO"]);
        Assert.Equal(string.Empty, mapped.Rows[0]["PO_NO"]);
        Assert.Equal(string.Empty, mapped.Rows[0]["PO_ITEM"]);
        Assert.Equal("IFS", mapped.Rows[0]["ORDER_SOURCE"]);
    }

    [Fact]
    public void Header_only_left_join_row_is_not_mapped_as_a_real_order_line()
    {
        DataTable source = CreateReadModel();
        DataRow header = source.NewRow();
        header["DeliverySessionLineId"] = DBNull.Value;
        source.Rows.Add(header);

        Assert.Throws<InvalidOperationException>(() => SessionViewGridMapper.Map(source));
    }

    [Fact]
    public void Missing_required_read_model_column_fails_with_explicit_contract_error()
    {
        var source = new DataTable();
        source.Columns.Add("DeliverySessionLineId", typeof(long));
        source.Columns.Add("CustomerPartNo", typeof(string));

        InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() => SessionViewGridMapper.Map(source));
        Assert.Contains("RequiredQty", ex.Message);
    }

    [Fact]
    public void Read_model_migration_uses_inner_join_and_returns_session_view_details()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "143_MES_DeliverySessionViewGridReadModel.sql"));
        Assert.Contains("INNER JOIN MES.FVN_DeliverySessionLine", sql);
        Assert.Contains("DeliverySessionLineId", sql);
        Assert.Contains("QrCount", sql);
        Assert.Contains("ScannedQty", sql);
        Assert.Contains("LocationNo", sql);
        Assert.Contains("ShortageQty", sql);
        Assert.DoesNotContain("LEFT JOIN MES.FVN_DeliverySessionLine", sql);
    }

    private static DataTable CreateReadModel()
    {
        var table = new DataTable();
        table.Columns.Add("DeliverySessionLineId", typeof(long));
        table.Columns.Add("DeliveryHour", typeof(string));
        table.Columns.Add("OrderSource", typeof(string));
        table.Columns.Add("CustomerPartNo", typeof(string));
        table.Columns.Add("FactoryPartNo", typeof(string));
        table.Columns.Add("CatalogNo", typeof(string));
        table.Columns.Add("Description", typeof(string));
        table.Columns.Add("Uom", typeof(string));
        table.Columns.Add("RequiredQty", typeof(decimal));
        table.Columns.Add("AllocatedQty", typeof(decimal));
        table.Columns.Add("ShippedQty", typeof(decimal));
        table.Columns.Add("ScannedQty", typeof(decimal));
        table.Columns.Add("QrCount", typeof(long));
        table.Columns.Add("LotNo", typeof(string));
        table.Columns.Add("LocationNo", typeof(string));
        table.Columns.Add("SourceLineKey", typeof(string));
        table.Columns.Add("LineStatus", typeof(string));
        return table;
    }
}
