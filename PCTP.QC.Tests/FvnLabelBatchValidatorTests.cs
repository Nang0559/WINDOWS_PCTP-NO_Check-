using System;
using System.Collections.Generic;
using System.Data;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FvnLabelBatchValidatorTests
{
    private const string Ulid = "01JQ8X7K2M9ABCDEF012345678";

    private static string V3(params FvnLabelContent[] lots) => FvnLabelCodec.Encode(new FvnLabelSnapshot
    {
        LabelId = Ulid,
        LabelCategory = "COMPONENT",
        LabelType = "CARTON",
        PartNo = "ABC-001",
        Site = "VN2W",
        Contents = new List<FvnLabelContent>(lots)
    });

    private static DataTable Labels(params string[] qrs)
    {
        var table = new DataTable();
        table.Columns.Add("QrPayload", typeof(string));
        foreach (string qr in qrs) table.Rows.Add(qr);
        return table;
    }

    [Fact]
    public void Valid_v3_batch_prints_every_lot_snapshot_line()
    {
        string qr = V3(new FvnLabelContent("A", 60m, "PCS"), new FvnLabelContent("B", 40m, "PCS"));
        var labels = Labels(qr);
        FvnLabelBatchValidator.DemandFvnV3(labels);

        var printTable = HandlingUnitLabelData.Prepare(labels);
        Assert.Equal("A  60 PCS" + Environment.NewLine + "B  40 PCS", printTable.Rows[0][FvnLabelPrintTable.ColLotLinesText]);
        Assert.Equal("100 PCS", printTable.Rows[0][FvnLabelPrintTable.ColTotalText]);
        Assert.Equal(qr, printTable.Rows[0][FvnLabelPrintTable.ColQrPayload]);
    }

    [Theory]
    [InlineData("FVN1|261207A0021A02E3|1")]
    [InlineData("FVNFG|ABC")]
    [InlineData("FVN-HU:00000000-0000-0000-0000-000000000001")]
    [InlineData("FVN|LOT|1")]
    public void Legacy_grammars_are_rejected_without_a_print_fallback(string qr)
    {
        Assert.Throws<InvalidOperationException>(() => FvnLabelBatchValidator.DemandFvnV3(Labels(qr)));
    }

    [Fact]
    public void Mixed_batch_is_rejected()
    {
        Assert.Throws<InvalidOperationException>(() => FvnLabelBatchValidator.DemandFvnV3(
            Labels(V3(new FvnLabelContent("A", 1m, "PCS")), "FVN1|261207A0021A02E3|1")));
    }

    [Fact]
    public void Empty_or_missing_qr_data_is_rejected()
    {
        Assert.Throws<InvalidOperationException>(() => FvnLabelBatchValidator.DemandFvnV3(null));
        Assert.Throws<InvalidOperationException>(() => FvnLabelBatchValidator.DemandFvnV3(new DataTable()));
        Assert.Throws<InvalidOperationException>(() => FvnLabelBatchValidator.DemandFvnV3(Labels()));
    }
}
