using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class StockHistoryAndQrProcedureMigrationTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration108_creates_site_scoped_history_report()
    {
        string sql = Read("108_MES_ReportStockHistory.source.sql");
        Assert.Contains("dbo.usp_FVN_Report_StockHistory", sql);
        Assert.Contains("SH.SiteCode=@SiteCode", sql);
        Assert.Contains("dbo.FVN_StockHistory", sql);
        Assert.Contains("dbo.FVN_SlotLot", sql);
        Assert.Contains("MigrationVersion='107'", sql);
        Assert.DoesNotContain("B7R2_FCC", TestSourceText.SqlCode(sql));
    }

    [Fact]
    public void Migration109_promotes_qr_lock_procedures_with_mp_sp_scope()
    {
        string sql = Read("109_MES_QrReaderLockProcedures.source.sql");
        foreach (string name in new[]
        {
            "usp_FVN_QrReaderMachine_WhoAmI",
            "usp_FVN_QrReaderMachine_List",
            "usp_FVN_QrReaderMachine_Upsert",
            "usp_FVN_QrReaderMachine_Remove",
            "usp_FVN_QrReaderLock_Acquire",
            "usp_FVN_QrReaderLock_Heartbeat",
            "usp_FVN_QrReaderLock_Release",
            "usp_FVN_QrReaderLock_List",
            "usp_FVN_QrReaderLock_ForceRelease",
            "usp_FVN_QrReaderMachine_CanReadAnyMode"
        })
            Assert.Contains(name, sql);

        Assert.Contains("ScanMode", sql);
        Assert.DoesNotContain("CREATE OR ALTER PROCEDURE", sql);
        Assert.Contains("N'MP'", sql);
        Assert.Contains("N'SP'", sql);
        Assert.DoesNotMatch(new Regex(@"(?im)CREATE OR ALTER PROCEDURE\s+dbo\.Usp_QrReader"), sql);
        Assert.DoesNotContain("B7R2_FCC", sql);
    }

    [Fact]
    public void StockHistoryRepository_is_site_scoped_and_has_no_bravo_sp_fallback()
    {
        string source = Read("StockHistoryRepository.source.cs");
        Assert.Contains("SH.SiteCode = @SiteCode", source);
        Assert.Contains("FROM dbo.FVN_StockHistory AS SH", source);
        Assert.Contains("WHERE SH.SiteCode = @SiteCode", source);
        Assert.Contains("usp_FVN_Report_StockHistory", source);
        // Current reader is ledger-only; it must not reintroduce legacy SlotLot/Bravo stock joins.
        Assert.DoesNotContain("dbo.FVN_SlotLot", source);
        Assert.DoesNotContain("ExecuteStoredProcedure(\"sp_GetStockHistory\"", source);
    }
}
