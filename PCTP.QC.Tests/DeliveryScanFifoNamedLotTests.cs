using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 240 and the legacy YMVN / HVN take-lot scripts (not executed against SQL Server).</summary>
public sealed class DeliveryScanFifoNamedLotTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void Migration240_patches_scan_procedure_once_after_the_canonical_stock_check_and_is_configured_only()
    {
        string sql = Read("240_MES_DeliveryScanFifoNamedLot.source.sql");
        Assert.Contains("THROW 58325,N''Canonical inventory is insufficient", sql);
        Assert.Contains("dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1", sql);
        Assert.Contains("l2.FifoAtUtc<@FifoChosenAt", sql);
        Assert.Contains("THROW 61710", sql);
        Assert.Contains("THROW 61715", sql);   // anchor must match exactly once
        Assert.Contains("CHARINDEX(N'THROW 61710',@Definition)=0", sql);   // idempotent
    }

    [Fact]
    public void YmvnLegacyBranch_refuses_duplicate_part_lines_and_writes_sttban()
    {
        string sql = Read("Usp_Qrcode_Take_LotYMVN2405.sql");
        Assert.Contains("THROW 51216", sql);
        Assert.Contains("d.STTBAN = CASE WHEN l.TONG_SLHVN >= l.SL_GIAO THEN l.STT", sql);
        Assert.DoesNotContain("ALTER TABLE", sql, StringComparison.OrdinalIgnoreCase);
    }
}
