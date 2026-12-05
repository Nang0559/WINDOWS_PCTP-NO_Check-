using System;
using System.Globalization;
using Xunit;
using PCTP.Shared.Helpers;

namespace PCTP.QC.Tests;

/// <summary>
/// Contract tests for the two real QR payload formats supplied for the PCTP
/// receiving and customer-delivery workflows. These tests exercise the production QRCodeParser as well as explicit wire-format contracts.
/// </summary>
public sealed class QrCodeFormatContractTests
{
    public const string ReceivingMasterLabel =
        "2608070085810078170000030500:22110-K2T-V000:07/08/2026:500:1:A010000000059136";

    public const string CustomerCartonLabel =
        "260807008581007817008000:22110-K2T-V000:07/08/2026:1000";

    [Theory]
    [InlineData("2610290059924081170005730005:B5V-E6300-00-00-80:29/10/2026:5", "26102900599240811700", "B5V-E6300-00-00-80")]
    [InlineData("2611050340930124150021060627:22102-K1A-N800:05/11/2026:627:2:A010000000129585", "26110503409301241500", "22102-K1A-N800")]
    public void ProductionParser_ExtractsCanonicalLot20FromBothQrFormats(
        string rawQr, string expectedLot20, string expectedItemCode)
    {
        var parsed = QRCodeParser.ParseQRCode(rawQr);

        Assert.Equal(expectedItemCode, parsed.ItemCode);
        Assert.Equal(expectedLot20, PCTP.Common.LotCodeHelper.GetFullKey(parsed.LotNo));
        Assert.Equal(rawQr, parsed.RawQr);
    }

    [Fact]
    public void ProductionParser_ParsesReceivingMasterLabel()
    {
        var parsed = QRCodeParser.ParseQRCode(ReceivingMasterLabel);

        Assert.True(parsed.IsTongPhieu);
        Assert.Equal("26080700858100781700", parsed.LotNo);
        Assert.Equal("2608070085810078170000030500", parsed.RawLotNoSL);
        Assert.Equal("22110-K2T-V000", parsed.ItemCode);
        Assert.Equal(500, parsed.Quantity);
        Assert.Equal("1", parsed.SoPhieuTong);
        Assert.Equal("A010000000059136", parsed.MaPhieu);
        Assert.Equal<DateTime?>(new DateTime(2026, 8, 7), parsed.ImportDate);
        Assert.Equal(ReceivingMasterLabel, parsed.RawQr);
    }

    [Fact]
    public void ProductionParser_ParsesCustomerCartonLabel()
    {
        var parsed = QRCodeParser.ParseQRCode(CustomerCartonLabel);

        Assert.False(parsed.IsTongPhieu);
        Assert.Equal("26080700858100781700", parsed.LotNo);
        Assert.Equal("260807008581007817008000", parsed.RawLotNoSL);
        Assert.Equal("22110-K2T-V000", parsed.ItemCode);
        Assert.Equal(1000, parsed.Quantity);
        Assert.Equal(new DateTime(2026, 8, 7), parsed.ImportDate);
        Assert.Equal(CustomerCartonLabel, parsed.RawQr);
    }

    [Theory]
    [InlineData("")]
    [InlineData("lot::07/08/2026:10")]
    [InlineData("lot:item:31/13/2026:10")]
    [InlineData("lot:item:07/08/2026:0")]
    [InlineData("lot:item:07/08/2026:-1")]
    [InlineData("lot:item:07/08/2026:abc")]
    [InlineData("lot:item:2026-08-07:10")]
    [InlineData("lot:item:07/08/2026:10:extra")]
    public void ProductionParser_RejectsMalformedQr(string qr)
    {
        Assert.Throws<FormatException>(() => QRCodeParser.ParseQRCode(qr));
    }

    [Fact]
    public void ReceivingMasterLabel_HasSixColonDelimitedFields()
    {
        var fields = ParseFields(ReceivingMasterLabel, expectedCount: 6);

        Assert.Equal("2608070085810078170000030500", fields[0]);
        Assert.Equal("22110-K2T-V000", fields[1]);
        Assert.Equal("07/08/2026", fields[2]);
        Assert.Equal("500", fields[3]);
        Assert.Equal("1", fields[4]);
        Assert.Equal("A010000000059136", fields[5]);
    }

    [Fact]
    public void CustomerCartonLabel_HasFourColonDelimitedFields()
    {
        var fields = ParseFields(CustomerCartonLabel, expectedCount: 4);

        Assert.Equal("260807008581007817008000", fields[0]);
        Assert.Equal("22110-K2T-V000", fields[1]);
        Assert.Equal("07/08/2026", fields[2]);
        Assert.Equal("1000", fields[3]);
    }

    [Fact]
    public void BothLabelTypes_ReferToSamePartAndManufacturingDate()
    {
        var receiving = ParseFields(ReceivingMasterLabel, 6);
        var carton = ParseFields(CustomerCartonLabel, 4);

        Assert.Equal(receiving[1], carton[1]);
        Assert.Equal(receiving[2], carton[2]);
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    public void EmptyQr_IsRejected(string qr)
    {
        Assert.Throws<ArgumentException>(() => ParseFields(qr, 4));
    }

    [Theory]
    [InlineData("a:b:c:d", 6)]
    [InlineData("a:b:c:d:e:f:g", 6)]
    [InlineData("a:b:c", 4)]
    [InlineData("a:b:c:d:e", 4)]
    public void WrongFieldCount_IsRejected(string qr, int expectedCount)
    {
        Assert.Throws<FormatException>(() => ParseFields(qr, expectedCount));
    }

    [Theory]
    [InlineData("2608070085810078170000030500::07/08/2026:500:1:A010000000059136", 6)]
    [InlineData(":22110-K2T-V000:07/08/2026:500:1:A010000000059136", 6)]
    [InlineData("260807008581007817008000:22110-K2T-V000:07/08/2026:", 4)]
    public void MissingRequiredWireField_IsRejected(string qr, int expectedCount)
    {
        Assert.Throws<FormatException>(() => ParseFields(qr, expectedCount));
    }

    [Theory]
    [InlineData("0")]
    [InlineData("-1")]
    [InlineData("abc")]
    public void QuantityMustBePositiveInteger(string quantity)
    {
        Assert.Throws<FormatException>(() => ParsePositiveQuantity(quantity));
    }

    [Fact]
    public void SuppliedQuantities_ArePositiveIntegers()
    {
        Assert.Equal(500, ParsePositiveQuantity(ParseFields(ReceivingMasterLabel, 6)[3]));
        Assert.Equal(1000, ParsePositiveQuantity(ParseFields(CustomerCartonLabel, 4)[3]));
    }

    [Theory]
    [InlineData("31/13/2026")]
    [InlineData("2026-08-07")]
    [InlineData("")]
    public void ManufacturingDateMustMatchDdMmYyyyAndBeValid(string date)
    {
        Assert.Throws<FormatException>(() => ParseDate(date));
    }

    [Fact]
    public void SuppliedDate_IsParsedWithExplicitDayFirstFormat()
    {
        var date = ParseDate(ParseFields(ReceivingMasterLabel, 6)[2]);

        Assert.Equal(new DateTime(2026, 8, 7), date);
    }

    [Fact]
    public void ReceivingAndCartonFormats_AreNotInterchangeable()
    {
        Assert.Throws<FormatException>(() => ParseFields(ReceivingMasterLabel, 4));
        Assert.Throws<FormatException>(() => ParseFields(CustomerCartonLabel, 6));
    }

    private static string[] ParseFields(string qr, int expectedCount)
    {
        if (string.IsNullOrWhiteSpace(qr))
            throw new ArgumentException("QR code cannot be empty.", nameof(qr));

        var fields = qr.Split(':');
        if (fields.Length != expectedCount)
            throw new FormatException($"Expected {expectedCount} QR fields, received {fields.Length}.");

        for (var i = 0; i < fields.Length; i++)
        {
            fields[i] = fields[i].Trim();
            if (fields[i].Length == 0)
                throw new FormatException($"QR field {i + 1} cannot be empty.");
        }

        return fields;
    }

    private static int ParsePositiveQuantity(string value)
    {
        if (!int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var quantity) ||
            quantity <= 0)
            throw new FormatException("QR quantity must be a positive integer.");

        return quantity;
    }

    private static DateTime ParseDate(string value)
    {
        if (!DateTime.TryParseExact(
                value,
                "dd/MM/yyyy",
                CultureInfo.InvariantCulture,
                DateTimeStyles.None,
                out var date))
            throw new FormatException("QR date must be a valid dd/MM/yyyy date.");

        return date;
    }
}
