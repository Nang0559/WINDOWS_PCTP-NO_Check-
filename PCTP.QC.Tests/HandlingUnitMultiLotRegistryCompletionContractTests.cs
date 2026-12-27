using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitMultiLotRegistryCompletionContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void RegistryListsEveryFgProcedureThatTheMergeAndDeliveryFlowCalls()
    {
        string sql = Read("316_MES_MultiLotReaderRegistryCompletion.sql");
        foreach (string name in new[]
        {
            "MES.usp_FVN_FgHU_Get", "MES.usp_FVN_FgHU_LabelData", "MES.usp_FVN_FgCombine_Pick",
            "MES.usp_FVN_FgCombine_Targets", "MES.usp_FVN_Delivery_ScanAndAllocate", "MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit"
        })
            Assert.Contains("(N'" + name + "')", sql, StringComparison.Ordinal);
        Assert.Contains("N'MIGRATION-316','FG'", sql, StringComparison.Ordinal);
        Assert.Contains("'B','REVIEW',NULL", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void PostEvidenceIsDowngradedUntilDatabaseTestsExist()
    {
        string sql = Read("316_MES_MultiLotReaderRegistryCompletion.sql");
        Assert.Contains("MultiLotReaderSet N'MES.usp_FVN_HandlingUnitOperation_Post','REVIEW'", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void ProductionCartonReadersAreNotUsedOnlyBecauseTriggersEnforceSingleLot()
    {
        string sql = Read("316_MES_MultiLotReaderRegistryCompletion.sql");
        Assert.Contains("tr_FVN_ProdOutCarton_NoMultiLot", sql, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_HUContent_NoMultiLotProdCarton", sql, StringComparison.Ordinal);
        Assert.Contains("61610", sql, StringComparison.Ordinal);
        Assert.Contains("61611", sql, StringComparison.Ordinal);
        foreach (string reader in new[] { "vw_FVN_ProductionOutputPackagePrint", "vw_FVN_ProductionOutputReceiptStatus", "usp_FVN_ProductionOutput_ReceiptClaim" })
            Assert.Contains("MultiLotReaderSet N'MES." + reader + "','NOT_USED'", sql, StringComparison.Ordinal);
        Assert.Contains("COUNT(DISTINCT c.HandlingUnitContentId)", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRequiresBlockModeAndRestoresPriorStatuses()
    {
        string sql = Read("316_ROLLBACK.sql");
        Assert.Contains("61622", sql, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUContent_NoMultiLotProdCarton", sql, StringComparison.Ordinal);
        Assert.Contains("Status='MULTILOT_READY'", sql, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("300_MES_HandlingUnitPhase1OperationalClosure.sql")]
    [InlineData("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql")]
    public void LineNoColumnIsAlwaysBracketed(string file)
    {
        // LineNo is a reserved word in T-SQL; migration 308 failed on it. Only @LineNo variables may stay bare.
        foreach (string line in Read(file).Split('\n'))
        {
            if (line.Contains("THROW", StringComparison.Ordinal) || Regex.IsMatch(line, @"N''?[^']*LineNo")) continue;
            Assert.False(Regex.IsMatch(line, @"(?<![@\[\w])LineNo(?![\w\]])"), file + ": " + line.Trim());
        }
    }

    [Theory]
    [InlineData("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql")]
    [InlineData("313_MES_HandlingUnitMultiLotAllowFg.sql")]
    [InlineData("316_MES_MultiLotReaderRegistryCompletion.sql")]
    public void ExecArgumentsAreNeverExpressions(string file)
    {
        string sql = Regex.Replace(Read(file), @"/\*.*?\*/", string.Empty, RegexOptions.Singleline);
        sql = Regex.Replace(sql, @"--[^\r\n]*", string.Empty);
        // Argument text is literal-aware: a ";" inside a string literal (evidence text) does not end the statement.
        var exec = new Regex(
            @"^[ \t]*(?:IF[^\r\n]*?\s)?EXEC(?:UTE)?\s+(?!\()(?:@\w+\s*=\s*)?(?<proc>[\w\.\[\]]+)(?<args>(?:N?'(?:[^']|'')*'|[^;'])*?)" +
            @"(?:;|\r?\n[ \t]*GO\b|\r?\n[ \t]*(?:END|ELSE|SELECT|INSERT|UPDATE|DELETE|DECLARE|SET|IF|BEGIN|COMMIT|ROLLBACK|FETCH|CLOSE|WHILE|RETURN|THROW)\b)",
            RegexOptions.IgnoreCase | RegexOptions.Multiline | RegexOptions.Singleline);
        foreach (Match m in exec.Matches(sql))
        {
            if (m.Groups["proc"].Value.StartsWith("sys.sp_executesql", StringComparison.OrdinalIgnoreCase)) continue;
            string args = Regex.Replace(m.Groups["args"].Value, @"N?'(?:[^']|'')*'", "''");
            Assert.False(Regex.IsMatch(args, @"\+|\bCASE\b|\w+\s*\("), file + ": EXEC " + m.Groups["proc"].Value + " has an expression argument.");
        }
    }
}
