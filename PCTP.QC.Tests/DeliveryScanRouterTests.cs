using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Một ô quét: tự phân biệt tem FCC / tem khách, quét thứ tự nào cũng được.</summary>
public sealed class DeliveryScanRouterTests
{
    private static CustomerLabelField F(string key, int index, bool required = true, string type = "STRING") =>
        new CustomerLabelField { Key = key, Index = index, Required = required, Type = type };

    private static CustomerLabelSpec Spec() => new CustomerLabelSpec
    {
        Formats = new List<CustomerLabelFormat>
        {
            new CustomerLabelFormat
            {
                Name = "FCC-4", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4,
                Fields = new List<CustomerLabelField> { F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1), F(LabelKey.Date, 2, false), F(LabelKey.Qty, 3, true, "INT") }
            },
            new CustomerLabelFormat
            {
                Name = "HVN-5", Role = LabelRole.Customer, Pairing = LabelPairing.Lot, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 5,
                Fields = new List<CustomerLabelField> { F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1), F(LabelKey.Date, 2, false), F(LabelKey.Qty, 3, true, "INT") }
            }
        }
    };

    private const string FccLabel = "26112613108873100001:23123-KPH-9002:261126:100";
    private const string CustomerLabel = "26112613108873100001:23123-KPH-9002:261126:100:X";

    [Fact]
    public void Classify_Distinguishes_Fcc_And_Customer_By_Role()
    {
        Assert.Equal(DeliveryScanKind.Fcc, DeliveryScanRouter.Classify(Spec(), FccLabel).Kind);
        Assert.Equal(DeliveryScanKind.Customer, DeliveryScanRouter.Classify(Spec(), CustomerLabel).Kind);
    }

    [Fact]
    public void Classify_Trims_Scanner_Suffix_And_Rejects_Unknown()
    {
        Assert.Equal(DeliveryScanKind.Fcc, DeliveryScanRouter.Classify(Spec(), FccLabel + "\r\n").Kind);
        var bad = DeliveryScanRouter.Classify(Spec(), "garbage");
        Assert.Equal(DeliveryScanKind.Unknown, bad.Kind);
        Assert.False(string.IsNullOrEmpty(bad.Error));
        Assert.Equal(DeliveryScanKind.Unknown, DeliveryScanRouter.Classify(null, FccLabel).Kind);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void PairBuffer_Completes_In_Either_Order(bool fccFirst)
    {
        var buffer = new DeliveryScanPairBuffer();
        if (fccFirst) buffer.Offer(DeliveryScanKind.Fcc, FccLabel); else buffer.Offer(DeliveryScanKind.Customer, CustomerLabel);
        Assert.False(buffer.IsComplete);
        if (fccFirst) buffer.Offer(DeliveryScanKind.Customer, CustomerLabel); else buffer.Offer(DeliveryScanKind.Fcc, FccLabel);
        Assert.True(buffer.IsComplete);
        Assert.Equal(FccLabel, buffer.Fcc);
        Assert.Equal(CustomerLabel, buffer.Customer);
        buffer.Clear();
        Assert.False(buffer.IsComplete);
    }

    [Fact]
    public void PairBuffer_Rescan_Same_Kind_Replaces_Pending()
    {
        var buffer = new DeliveryScanPairBuffer();
        Assert.False(buffer.Offer(DeliveryScanKind.Fcc, FccLabel));
        Assert.False(buffer.Offer(DeliveryScanKind.Fcc, FccLabel));          // quét lại đúng tem: không tính là thay
        Assert.True(buffer.Offer(DeliveryScanKind.Fcc, FccLabel + "9"));
        Assert.Equal(FccLabel + "9", buffer.Fcc);
        Assert.Throws<ArgumentException>(() => buffer.Offer(DeliveryScanKind.Unknown, "x"));
    }

    [Fact]
    public void ExecutionForm_Uses_Single_Scan_Box_And_Router()
    {
        string form = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "DeliverySessionExecutionForm.source.cs"));
        Assert.Contains("ClassifyDeliveryScan", form);
        Assert.Contains("DeliveryScanPairBuffer", form);
        Assert.Contains("ReadOnly = true", form);   // hai ô FCC/khách chỉ hiển thị, không nhập tay
        Assert.DoesNotContain("_fcc.KeyDown", form);
        Assert.DoesNotContain("_customer.KeyDown", form);
    }

    [Fact]
    public void GhepLotPrint_Migration_Follows_Fvn_Naming_And_Sql2016()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "171_MES_GhepLotPrintProcedure.sql"));
        foreach (string name in new[] { "dbo.FVN_DeliveryGhepLotPrintTmp", "dbo.FVN_GhepLotPrintLineType",
                                        "dbo.usp_FVN_Delivery_StageGhepLotPrint", "dbo.usp_FVN_Report_MergeLotLabel" })
            Assert.Contains(name, sql);
        Assert.Contains("REFERENCES dbo.FVN_PCTPSite(SiteCode)", sql);
        Assert.Contains("@SiteCode", sql);
        // Code (bỏ phần comment đầu file) không được dùng object Bravo cũ, tên không tiền tố, hay cú pháp > SQL 2016 RTM.
        string code = sql.Substring(sql.IndexOf("*/", StringComparison.Ordinal));
        foreach (string forbidden in new[] { "B00CtTmp", "usp_sys_DefaultTable", "B20Item", "Split(", "TMPLOTGHEP",
                                             "CREATE OR ALTER", "STRING_AGG", "STRING_SPLIT", "CREATE PROCEDURE dbo.Usp_gheplot" })
            Assert.DoesNotContain(forbidden, code);
    }

    [Fact]
    public void SqlRepository_Calls_Fvn_Procedures_Not_Legacy_Gheplot_Objects()
    {
        string repo = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "SqlRepository.source.cs"));
        Assert.Contains("dbo.usp_FVN_Delivery_StageGhepLotPrint", repo);
        Assert.Contains("dbo.usp_FVN_Report_MergeLotLabel", repo);
        Assert.DoesNotContain("INSERT INTO TMPLOTGHEP", repo);
        Assert.DoesNotContain("\"Usp_gheplotPrint\"", repo);
    }

    [Fact]
    public void Classify_ComponentLabel_IsUnknown_WithSpecificMessage()
    {
        DeliveryScanClassification r = DeliveryScanRouter.Classify(Spec(), "FVN1|261207A0021A02E3|2");

        Assert.Equal(DeliveryScanKind.Unknown, r.Kind);
        Assert.Contains("tem linh kiện", r.Error);
        Assert.Contains("261207A0021A02E3", r.Error);
        Assert.Contains("tem 2", r.Error);
    }

    [Fact]
    public void Classify_ComponentLabelWithoutTemNo_StillExplainsLot()
    {
        DeliveryScanClassification r = DeliveryScanRouter.Classify(Spec(), "FVN1|261207A0021A02E3");

        Assert.Equal(DeliveryScanKind.Unknown, r.Kind);
        Assert.Contains("261207A0021A02E3", r.Error);
        Assert.DoesNotContain("tem 0", r.Error);
    }

    [Fact]
    public void Classify_MalformedFvn1Label_KeepsGenericParseError()
    {
        DeliveryScanClassification r = DeliveryScanRouter.Classify(Spec(), "FVN1|A|B|C");

        Assert.Equal(DeliveryScanKind.Unknown, r.Kind);
        Assert.DoesNotContain("tem linh kiện", r.Error);
    }

    [Fact]
    public void Classify_RealFccLabel_IsNotAffectedByComponentLabelHandling()
    {
        Assert.Equal(DeliveryScanKind.Fcc, DeliveryScanRouter.Classify(Spec(), FccLabel).Kind);
    }

    [Fact]
    public void Classify_MesHandlingUnitQr_As_Fcc_WithoutCustomerFormatParsing()
    {
        const string huQr = "FVN-HU:12345678-1234-1234-1234-123456789012";
        DeliveryScanClassification r = DeliveryScanRouter.Classify(null, huQr);
        Assert.Equal(DeliveryScanKind.Fcc, r.Kind);
        Assert.Equal("MES-HU", r.FormatName);
    }

    [Fact]
    public void Classify_Malformed_MesHandlingUnitQr_IsRejected()
    {
        DeliveryScanClassification r = DeliveryScanRouter.Classify(Spec(), "FVN-HU:not-a-guid");
        Assert.Equal(DeliveryScanKind.Unknown, r.Kind);
        Assert.Contains("không đúng định dạng", r.Error);
    }

    [Fact]
    public void MultiLotHuDelivery_Uses_AllowFg_And_Requires_ExplicitQty_ForNativeHuQr()
    {
        string huService = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "HandlingUnitOperationService.source.cs"));
        string phieuService = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuService.source.cs"));
        Assert.Contains("\"ALLOW_FG\"", huService);
        Assert.Contains("isHandlingUnitQr", phieuService);
        Assert.Contains("quantity.HasValue", phieuService);
        Assert.Contains("Pairing=PO_PART", phieuService);
        Assert.Contains("ScanDeliverySession_ScanMultiLot", phieuService) == false;
    }
}
