using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryAddCmdMangRetiredFunctionTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void CheckCoMaNG_never_executes_the_missing_legacy_scalar_function()
    {
        string source = Read("PhieuValidationRepository.source.cs");
        Assert.DoesNotContain("SELECT dbo.ufn_QRcode_ADD_CMD_MANG()", source);
    }

    [Fact]
    public void CheckCoMaNG_reads_the_site_scoped_canonical_qr_stream_with_validated_table_names()
    {
        string source = Read("PhieuValidationRepository.source.cs");
        Assert.Contains("Db.ValidateTableName(tenBan);", source);
        Assert.Contains("dbo.[{qrTable}]", source);
        Assert.Contains("d.SiteCode = @site AND d.MAHANGFCC = t.MAHANG", source);
        Assert.Contains("FVN_DocQrCodeDb", source);
    }
}
