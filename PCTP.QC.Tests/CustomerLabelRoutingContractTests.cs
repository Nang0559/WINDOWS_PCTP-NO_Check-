using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class CustomerLabelRoutingContractTests
{
    private static string ReadCopiedSource(string fileName)
    {
        string path = Path.Combine(AppContext.BaseDirectory, fileName);
        Assert.True(File.Exists(path), "QC source contract file missing: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void PresenterSkipsLegacyGearValidatorWhenLabelFormatsExist()
    {
        string source = ReadCopiedSource("DocQrPresenter.source.cs");
        Assert.Contains("hasConfiguredLabels", source);
        Assert.Contains("if (hasConfiguredLabels)", source);
        Assert.Contains("ValidateScan(rawQr", source);
    }

    [Fact]
    public void ConfiguredScanRoutesFromParsedLabelWithoutLegacyStringRoundTrip()
    {
        string source = ReadCopiedSource("DocQRScanEngine.source.cs");
        Assert.Contains("ScanYMVN_SixParts(label", source);
        Assert.Contains("label.EffectivePairing", source);
        Assert.DoesNotContain("label.ToLegacyParts()", source);
        Assert.DoesNotContain("string.Join(\":\", parts)", source);
        Assert.Contains("return ScanTemYamaha(label.Get(LabelKey.PartNo)", source);
        Assert.Contains("private ScanResult ScanTemYamaha(string partNo, string orderNo, int slTem)", source);
        Assert.Contains("return ScanTemYamaha(partNo, orderNo, slTem)", source);
    }

    [Fact]
    public void ConfiguredMesScanPassesPartLotAndPoPairingToSql()
    {
        string source = ReadCopiedSource("DeliverySessionReadModelRepository.lifecycle.source.cs");
        Assert.Contains("@ParsedPartNo", source);
        Assert.Contains("@ParsedLotNo", source);
        Assert.Contains("@ParsedOrderNo", source);
        Assert.Contains("@Pairing", source);
    }

    [Fact]
    public void MesSqlMigrationEnforcesSelectedPartPoAndExactLotKey()
    {
        string sql = ReadCopiedSource("162_MES_DeliverySessionConfiguredLabelPairing.sql");
        Assert.Contains("@ParsedPartNo", sql);
        Assert.Contains("@ParsedOrderNo", sql);
        Assert.Contains("PO_PART", sql);
        Assert.Contains("@ParsedLotNo", sql);
        Assert.Contains("LEFT(l.LotNo,20)", sql);
        Assert.Contains("OPENJSON(@LineSourcePayload)", sql);
        Assert.Contains("161", sql);
        Assert.Contains("NCHAR(9)", sql);
        Assert.Contains("NCHAR(160)", sql);
    }

    [Fact]
    public void MesSessionValidationUsesSelectedLineAndBoundsPoPartQuantity()
    {
        string source = ReadCopiedSource("PhieuService.session-view.source.cs");
        Assert.Contains("LoadLine(session.DeliverySessionId, lineId)", source);
        Assert.Contains("NormalizePartNo", source);
        Assert.Contains("scanQuantity > labelQuantity", source);
        Assert.Contains("RequiredQty", source);
    }

    [Fact]
    public void SessionOrderAdapterPreservesOrderReferenceForPoPartValidation()
    {
        string source = ReadCopiedSource("DeliverySessionOrderAdapter.source.cs");
        Assert.Contains("SerializeOrderReferencePayload(row)", source);
        Assert.Contains("payload[column.ColumnName]", source);
    }
}
