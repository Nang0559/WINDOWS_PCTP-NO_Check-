using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FvnDeliveryStockCommandFactoryContractTests
{
    private static string Read()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FvnDeliveryStockCommandFactory.source.cs"));

    [Fact]
    public void Factory_reads_canonical_staging_and_claimed_qr_by_site_customer_and_part()
    {
        string source = Read();
        Assert.Contains("dbo.FVN_DeliveryTmpLine", source);
        Assert.Contains("FVN_DocQrCode", source);
        Assert.Contains("QrRowId", source);
        Assert.Contains("qrStream + \":\"", source);
        Assert.Contains("PartNoFcc=@part", source);
        Assert.Contains("STTBAN=@stt", source);
        Assert.Contains("FVN_SlotLot", source);
    }

    [Fact]
    public void Factory_fails_closed_on_unmatched_qr_or_physical_slotlot_supply()
    {
        string source = Read();
        Assert.Contains("claimed QR quantity does not equal delivery quantity", source);
        Assert.Contains("SlotLot projection cannot allocate", source);
        Assert.Contains("matches multiple physical LOT values", source);
        Assert.DoesNotContain("Usp_Qrcode_Update_Stock2405", source);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", source);
        Assert.DoesNotContain("UPDATE dbo.FVN_SlotLot", source);
    }
}
