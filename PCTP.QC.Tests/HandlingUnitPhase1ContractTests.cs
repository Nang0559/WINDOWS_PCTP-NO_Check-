using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitPhase1ContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Theory]
    [InlineData("295_MES_ComponentLabelIdentityBeforePrint.sql")]
    [InlineData("296_MES_SharedLabelPrintIdentity.sql")]
    [InlineData("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql")]
    [InlineData("298_MES_HandlingUnitLegacyClassificationAndTransformGuard.sql")]
    [InlineData("300_MES_HandlingUnitPhase1OperationalClosure.sql")]
    public void ExecArgumentsAreNeverExpressions(string file)
    {
        // T-SQL rejects '+', CASE and function calls as EXEC parameter values (Msg 102).
        string sql = Regex.Replace(Read(file), @"/\*.*?\*/", string.Empty, RegexOptions.Singleline);
        sql = Regex.Replace(sql, @"--[^\r\n]*", string.Empty);
        var exec = new Regex(
            @"^[ \t]*(?:IF[^\r\n]*?\s)?EXEC(?:UTE)?\s+(?!\()(?:@\w+\s*=\s*)?(?<proc>[\w\.\[\]]+)(?<args>[^;]*?)" +
            @"(?:;|\r?\n[ \t]*GO\b|\r?\n[ \t]*(?:END|ELSE|SELECT|INSERT|UPDATE|DELETE|DECLARE|SET|IF|BEGIN|COMMIT|ROLLBACK|FETCH|CLOSE|WHILE|RETURN|THROW)\b)",
            RegexOptions.IgnoreCase | RegexOptions.Multiline | RegexOptions.Singleline);
        foreach (Match m in exec.Matches(sql))
        {
            string args = Regex.Replace(m.Groups["args"].Value, @"N?'(?:[^']|'')*'", "''");
            Assert.False(Regex.IsMatch(args, @"\+|\bCASE\b|\w+\s*\("),
                file + ": EXEC " + m.Groups["proc"].Value + " has an expression argument.");
        }
    }

    [Fact]
    public void LegacyClassificationUsesOnlyObjectiveEvidenceOrNamedApprover()
    {
        string sql = Read("298_MES_HandlingUnitLegacyClassificationAndTransformGuard.sql");
        Assert.Contains("vw_FVN_HandlingUnitLegacyEvidence", sql, StringComparison.Ordinal);
        Assert.Contains("'NEEDS_REVIEW'", sql, StringComparison.Ordinal);
        Assert.Contains("ApprovedBy nvarchar(100) NOT NULL", sql, StringComparison.Ordinal);
        Assert.Contains("59813", sql, StringComparison.Ordinal);
        Assert.Contains("'STATUS_CORRECTED'", sql, StringComparison.Ordinal);
        Assert.Contains("M298-RECLASS-", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LegacyTransformGuardDefaultsToWarnAndCanBlock()
    {
        string sql = Read("298_MES_HandlingUnitLegacyClassificationAndTransformGuard.sql");
        Assert.Contains("'LEGACY_HU_TRANSFORM_MODE','WARN'", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUSplitMerge_LegacyGuard", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_ComponentLotCombine_LegacyGuard", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_FgLotCombine_LegacyGuard", sql, StringComparison.Ordinal);
        Assert.Contains("59820", sql, StringComparison.Ordinal);
        Assert.Contains("vw_FVN_HandlingUnitOperationHistory", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRefusesAfterReclassification()
    {
        string sql = Read("298_ROLLBACK.sql");
        Assert.Contains("59852", sql, StringComparison.Ordinal);
        Assert.Contains("M298-RECLASS-%", sql, StringComparison.Ordinal);
    }
}
