using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryCommandQrClaimPartNoMigrationTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration113_claims_only_canonical_factory_partno()
    {
        string sql = Read("113_MES_DeliveryCommandQrClaimPartNo.source.sql");
        Assert.Contains("INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartNo,QrKey)", sql);
        Assert.Contains("WHERE SiteCode=@SiteCode AND QrKey=@QrKey", sql);
        Assert.Contains("UPDLOCK,HOLDLOCK", sql);
        Assert.DoesNotContain("INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartCode,QrKey)", sql);
        Assert.Contains("MigrationVersion='110'", sql);
        Assert.Contains("MigrationVersion='113'", sql);
    }
}
