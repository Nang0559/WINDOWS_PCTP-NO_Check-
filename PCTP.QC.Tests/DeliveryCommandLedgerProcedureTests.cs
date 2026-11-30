using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryCommandLedgerProcedureTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration110_has_site_scoped_ledger_and_atomic_qr_claim_procedures()
    {
        string sql = Read("110_MES_DeliveryCommandLedgerProcedures.source.sql");
        Assert.Contains("SiteCode,BusinessKey", sql);
        Assert.Contains("SiteCode,QrKey", sql);
        Assert.Contains("PartNo nvarchar(100) NOT NULL", sql);
        Assert.Contains("INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartNo,QrKey)", sql);
        Assert.DoesNotContain("INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartCode,QrKey)", sql);
        Assert.Contains("usp_FVN_DeliveryCommandLedger_Find", sql);
        Assert.Contains("usp_FVN_DeliveryCommandLedger_Insert", sql);
        Assert.Contains("usp_FVN_DeliveryCommandQr_Claim", sql);
        Assert.Contains("UPDLOCK,HOLDLOCK", sql);
        Assert.Contains("MigrationVersion='109'", sql);
    }

    [Fact]
    public void Delivery_command_ledger_repository_uses_only_the_site_scoped_procedures()
    {
        string source = Read("DeliveryCommandLedgerRepository.source.cs");
        Assert.Contains("usp_FVN_DeliveryCommandLedger_Find", source);
        Assert.Contains("usp_FVN_DeliveryCommandLedger_Insert", source);
        Assert.Contains("usp_FVN_DeliveryCommandQr_Claim", source);
        Assert.Contains("_site.SiteCode", source);
        Assert.DoesNotContain("INSERT INTO dbo.FVN_DeliveryCommandLedger", source);
        Assert.DoesNotContain("INSERT INTO dbo.FVN_DeliveryCommandQr", source);
    }
}
