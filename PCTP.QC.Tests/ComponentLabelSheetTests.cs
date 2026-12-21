using System;
using System.Data;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentLabelSheetTests
{
    [Theory]
    [InlineData(0, 0)]
    [InlineData(1, 1)]
    [InlineData(15, 1)]
    [InlineData(16, 1)]
    [InlineData(17, 2)]
    [InlineData(32, 2)]
    [InlineData(33, 3)]
    public void A4_component_sheet_uses_sixteen_labels_per_page(int count, int expectedPages)
    {
        Assert.Equal(expectedPages, LabelSheetPagination.PageCount(count, 16));
    }

    [Fact]
    public void Component_label_data_prints_each_lot_quantity_and_uom_from_v3_snapshot()
    {
        var source = new DataTable();
        source.Columns.Add("QrPayload", typeof(string));
        source.Columns.Add("PartNo", typeof(string));
        source.Columns.Add("IssuedQty", typeof(decimal));
        source.Columns.Add("LotNo", typeof(string));
        source.Columns.Add("TemNo", typeof(int));
        source.Rows.Add(FvnLabelCodec.Encode(new FvnLabelSnapshot
        {
            LabelId = Guid.NewGuid().ToString("D"),
            LabelCategory = FvnLabelCodec.CategoryComponent,
            LabelType = FvnLabelCodec.TypeCarton,
            Site = "HN",
            PartNo = "PART-1",
            Contents = new[]
            {
                new FvnLabelContent("LOT-A", 60m, "PCS"),
                new FvnLabelContent("LOT-B", 40m, "PCS")
            }
        }), "PART-1", 100m, "", 1);

        DataTable labels = PCTP.Modules.KhoLinhKien.ComponentPoLabelData.PrepareSheet(source, new DateTime(2026, 12, 21));

        Assert.Equal("100 PCS", labels.Rows[0]["QtyText"]);
        Assert.Equal("HN", labels.Rows[0]["SiteCode"]);
        Assert.Equal("LOT-A: 60 PCS\nLOT-B: 40 PCS", labels.Rows[0]["LotListMultiline"]);
    }
}
