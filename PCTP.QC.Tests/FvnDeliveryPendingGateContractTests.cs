using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FvnDeliveryPendingGateContractTests
{
    private static string Read()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FvnDeliveryPendingGate.source.cs"));

    [Fact]
    public void CanonicalGate_archives_delivery_and_links_ledger_inside_existing_transaction()
    {
        string source = Read();
        Assert.Contains("HasTransaction", source);
        Assert.Contains("dbo.FVN_DeliveryTmpLine", source);
        Assert.Contains("dbo.FVN_LUUPHIEUGIAOHANG", source);
        Assert.Contains("dbo.FVN_DeliveryCommandLedger", source);
        Assert.Contains("dbo.FVN_DeliveryCommandQr", source);
        Assert.Contains("dbo.FVN_DeliveryCommandDeliveryRow", source);
        Assert.Contains("dbo.FVN_DeliveryQrArchive", source);
        Assert.Contains("ArchiveAndRemoveClaimedQr", source);
        Assert.Contains("command.QrStream", source);
        Assert.Contains("stream-prefixed QrRowId", source);
        Assert.Contains("FVN_DeliveryQrArchive", source);
        Assert.Contains("DeliveryRowId", source);
        Assert.Contains("STATUSDOC=N'OK'", source);
    }

    [Fact]
    public void CanonicalGate_matches_qr_to_staged_customer_part_not_factory_label_code()
    {
        string source = Read();
        Assert.Contains("q.MAHANGHVN=@customerPart", source);
        Assert.DoesNotContain("q.MAHANGFCC=@customerPart", source);
    }

    [Fact]
    public void CanonicalGate_does_not_mutate_legacy_delivery_or_stock_tables()
    {
        string source = Read();
        Assert.DoesNotContain("FROM dbo.TMPPHIEUGIAOHANG", source);
        Assert.DoesNotContain("UPDATE dbo.TMPPHIEUGIAOHANG", source);
        Assert.DoesNotContain("FROM dbo.LUUDOCQRCODE", source);
        Assert.DoesNotContain("DELETE FROM dbo.LUUDOCQRCODE", source);
        Assert.DoesNotContain("Usp_Qrcode_Update_Stock2405", source);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", source);
        Assert.DoesNotContain("UPDATE dbo.FVN_SlotLot", source);
    }
}
