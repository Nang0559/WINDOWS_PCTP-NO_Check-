using System;
using System.Collections.Generic;
using System.Data;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Patch A: tem đã là QR FVN v3 phải in từ snapshot (UNIFIED_LABEL_STANDARD §5, §13 #22); không trộn với QR cũ.</summary>
public sealed class FvnLabelPrintRouterTests
{
    private const string Ulid = "01JQ8X7K2M9ABCDEF012345678";

    private static string V3(params FvnLabelContent[] lots) => FvnLabelCodec.Encode(new FvnLabelSnapshot
    {
        LabelId = Ulid, LabelCategory = "COMPONENT", LabelType = "CARTON", PartNo = "ABC-001", Site = "VN2W",
        Contents = new List<FvnLabelContent>(lots)
    });

    private static DataTable Labels(params string[] qrs)
    {
        var t = new DataTable();
        t.Columns.Add("QrPayload", typeof(string));
        foreach (string q in qrs) t.Rows.Add(q);
        return t;
    }

    [Fact]
    public void All_v3_rows_route_to_fvn_and_print_every_lot_line()
    {
        string qr = V3(new FvnLabelContent("A", 60m, "PCS"), new FvnLabelContent("B", 40m, "PCS"));
        var labels = Labels(qr);
        Assert.Equal(FvnPrintRoute.Fvn, FvnLabelPrintRouter.Classify(labels));

        var table = FvnLabelPrintRouter.BuildFvnTable(labels);
        Assert.Equal("A  60 PCS" + Environment.NewLine + "B  40 PCS", table.Rows[0][FvnLabelPrintTable.ColLotLinesText]);
        Assert.Equal("100 PCS", table.Rows[0][FvnLabelPrintTable.ColTotalText]);
        Assert.Equal(qr, table.Rows[0][FvnLabelPrintTable.ColQrPayload]); // REPRINT giữ nguyên payload
    }

    [Theory]
    [InlineData("FVN1|261207A0021A02E3|1")]
    [InlineData("FVNFG|ABC")]
    [InlineData("FVN-HU:00000000-0000-0000-0000-000000000001")]
    [InlineData("FVN|LOT|1")]
    public void Legacy_only_rows_stay_on_legacy_route(string legacy)
    {
        Assert.Equal(FvnPrintRoute.Legacy, FvnLabelPrintRouter.Classify(Labels(legacy)));
    }

    [Fact]
    public void Mixed_v3_and_legacy_batch_is_rejected()
    {
        var labels = Labels(V3(new FvnLabelContent("A", 1m, "PCS")), "FVN1|261207A0021A02E3|1");
        var ex = Assert.Throws<InvalidOperationException>(() => FvnLabelPrintRouter.Classify(labels));
        Assert.Contains("trộn", ex.Message);
    }

    [Fact]
    public void Empty_null_or_missing_column_is_legacy_so_existing_validation_reports_it()
    {
        Assert.Equal(FvnPrintRoute.Legacy, FvnLabelPrintRouter.Classify(null));
        Assert.Equal(FvnPrintRoute.Legacy, FvnLabelPrintRouter.Classify(new DataTable()));
        Assert.Equal(FvnPrintRoute.Legacy, FvnLabelPrintRouter.Classify(Labels()));
    }
}
