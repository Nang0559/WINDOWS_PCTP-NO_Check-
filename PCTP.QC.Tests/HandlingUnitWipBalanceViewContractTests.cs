using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 300 re-issued vw_FVN_HandlingUnitWipBalance from an older text and dropped columns that later migrations
/// (and the live text of usp_FVN_ComponentIssue_PostHandlingUnit) still read; migration 307 then failed with Msg 207.
/// Migration 306a restores the 226 definition. These tests keep the two in step.
/// </summary>
public sealed class HandlingUnitWipBalanceViewContractTests
{
    private const string View = "ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance";

    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    private static string Normalize(string sql) => Regex.Replace(sql, @"\s+", string.Empty);

    private static string LastViewBatch(string sql)
    {
        int start = sql.LastIndexOf(View, StringComparison.OrdinalIgnoreCase);
        Assert.True(start >= 0, "view definition not found");
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        return end < 0 ? sql.Substring(start) : sql.Substring(start, end - start);
    }

    [Fact]
    public void RestoreMigrationReissuesTheMigration226ViewVerbatim()
    {
        string restored = LastViewBatch(Read("306a_MES_RestoreHandlingUnitWipBalanceView.sql"));
        string original = LastViewBatch(Read("226_MES_ComponentLineageViewsAndTemSplitMerge.sql"));
        Assert.Equal(Normalize(original), Normalize(restored));
    }

    [Theory]
    [InlineData("AS EffectivePackedQty")]
    [InlineData("AS DirectReturnedQty")]
    [InlineData("AS SplitOutQty")]
    [InlineData("AS SplitInQty")]
    [InlineData("AS MergeOutQty")]
    [InlineData("AS MergeInQty")]
    [InlineData("'DIRECT_ISSUE'")]
    [InlineData("'DIRECT_RETURN'")]
    [InlineData("WHEN h.HandlingUnitStatus='VOID' THEN 'VOID'")]
    public void RestoredViewKeepsEveryColumnAndRuleThatDependantsNeed(string fragment)
    {
        Assert.Contains(fragment, LastViewBatch(Read("306a_MES_RestoreHandlingUnitWipBalanceView.sql")), StringComparison.Ordinal);
    }

    [Fact]
    public void RestoreMigrationRunsBefore307AndIsLedgerGuarded()
    {
        const string restore = "306a_MES_RestoreHandlingUnitWipBalanceView.sql";
        Assert.True(string.CompareOrdinal("306_MES_HandlingUnitReplacementLookup.sql", restore) < 0);
        Assert.True(string.CompareOrdinal(restore, "307_MES_HandlingUnitMultiLotReaderGuards.sql") < 0);

        string sql = Read(restore);
        Assert.Contains("IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='306a') SET NOEXEC ON;", sql, StringComparison.Ordinal);
        Assert.Contains("SET NOEXEC OFF;", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('306a'", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentIssue_PostHandlingUnit", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.Ordinal);
    }
}
