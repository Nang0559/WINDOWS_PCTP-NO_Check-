using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Tem thùng HU thành phẩm (FG_HU_CARTON) theo UNIFIED_LABEL_STANDARD.md §5.1, §13 #19 và #22.</summary>
public sealed class HandlingUnitLabelDataTests
{
    private const string Uuid = "00000000-0000-0000-0000-0000000000a1";

    private static string Qr(params FvnLabelContent[] lots) => FvnLabelCodec.Encode(new FvnLabelSnapshot
    {
        LabelId = Uuid, LabelCategory = FvnLabelCodec.CategoryFg, LabelType = FvnLabelCodec.TypeCarton,
        PartNo = "ABC-001", Site = "VN2W", Contents = new List<FvnLabelContent>(lots)
    });

    private static DataTable Raw(params string[] qrs)
    {
        var t = new DataTable();
        t.Columns.Add("QrPayload", typeof(string));
        t.Columns.Add("ProductionLotCode", typeof(string)); // cột cũ: không được dùng để in
        foreach (string q in qrs) t.Rows.Add(q, "LOT-DAI-DIEN-CU");
        return t;
    }

    [Fact]
    public void Multi_lot_carton_prints_title_labelid_site_each_lot_and_total_from_the_qr()
    {
        DataTable t = HandlingUnitLabelData.Prepare(Raw(Qr(
            new FvnLabelContent("26A12001-A", 60m, "PCS"), new FvnLabelContent("26A12001-B", 40m, "PCS"))));

        DataRow r = Assert.Single(t.Rows.Cast<DataRow>());
        Assert.Equal("FVN - CARTON", r[FvnLabelPrintTable.ColTitle]);
        Assert.Equal(Uuid, r[FvnLabelPrintTable.ColLabelId]);
        Assert.Equal("ABC-001", r[FvnLabelPrintTable.ColPartNo]);
        Assert.Equal("VN2W", r[FvnLabelPrintTable.ColSite]);
        Assert.Equal("26A12001-A  60 PCS" + Environment.NewLine + "26A12001-B  40 PCS", r[FvnLabelPrintTable.ColLotLinesText]);
        Assert.True((bool)r[FvnLabelPrintTable.ColShowTotal]);
        Assert.Equal("100 PCS", r[FvnLabelPrintTable.ColTotalText]);
    }

    [Fact]
    public void Single_lot_carton_has_one_lot_line_and_no_total()
    {
        DataRow r = HandlingUnitLabelData.Prepare(Raw(Qr(new FvnLabelContent("26A12001", 100m, "PCS")))).Rows[0];
        Assert.Equal("26A12001  100 PCS", r[FvnLabelPrintTable.ColLotLinesText]);
        Assert.False((bool)r[FvnLabelPrintTable.ColShowTotal]);
    }

    [Fact]
    public void Row_count_and_order_follow_the_raw_table()
    {
        string a = Qr(new FvnLabelContent("L1", 1m, "PCS"));
        string b = Qr(new FvnLabelContent("L2", 2m, "PCS"));
        DataTable t = HandlingUnitLabelData.Prepare(Raw(a, b));
        Assert.Equal(2, t.Rows.Count);
        Assert.Equal("L1  1 PCS", t.Rows[0][FvnLabelPrintTable.ColLotLinesText]);
        Assert.Equal("L2  2 PCS", t.Rows[1][FvnLabelPrintTable.ColLotLinesText]);
    }

    [Theory]
    [InlineData("FVNFG|L1|1")]
    [InlineData("FVN-HU:3F2504E0-4F89-11D3-9A0C-0305E82C3301")]
    [InlineData("FVN|!!!not-base64!!!")]
    [InlineData("")]
    public void Non_fvn_v3_qr_is_rejected_without_fallback(string qr)
    {
        Assert.Throws<InvalidOperationException>(() => HandlingUnitLabelData.Prepare(Raw(qr)));
    }

    [Fact]
    public void Table_without_qr_column_is_rejected()
    {
        Assert.Throws<InvalidOperationException>(() => HandlingUnitLabelData.Prepare(new DataTable()));
    }
}
