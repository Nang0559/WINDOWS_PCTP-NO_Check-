using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitMergeSourceLotGuardTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void MigrationIsSql2016CompatibleAndRequiresTheCurrentHuCutoverChain()
    {
        string sql = Read("315_MES_HandlingUnitMergeSourceLotGuard.sql");
        string executable = Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", executable, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='314'", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='313'", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitMergeSourceGuardBackup", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void AddLineAndDatabaseTriggersRejectDuplicateLotAndMultiLotSourceHu()
    {
        string sql = Read("315_MES_HandlingUnitMergeSourceLotGuard.sql");
        Assert.Contains("THROW 63157", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63158", sql, StringComparison.Ordinal);
        Assert.Contains("CREATE TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard", sql, StringComparison.Ordinal);
        Assert.Contains("CREATE TRIGGER MES.tr_FVN_HUOperation_MergePostGuard", sql, StringComparison.Ordinal);
        Assert.Contains("COUNT(DISTINCT l.HandlingUnitId)>1", sql, StringComparison.Ordinal);
        Assert.Contains("OperationType=''MERGE''", sql, StringComparison.Ordinal);
        Assert.Contains("LineRole=''SOURCE''", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRestoresOnlyTheExactDefinitionInstalledByMigration315()
    {
        string sql = Read("315_ROLLBACK.sql");
        Assert.Contains("HASHBYTES('SHA2_256'", sql, StringComparison.Ordinal);
        Assert.Contains("AddLine đã được sửa sau migration 315", sql, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard", sql, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUOperation_MergePostGuard", sql, StringComparison.Ordinal);
    }
}
