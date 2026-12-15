using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentReceiptOriginalLabelAfterReceiptTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ReceiptHelperRequestsOriginalHuLabelForPartialAndFullFinalReceipt()
    {
        string sql = Read("320_MES_ComponentReceiptOriginalLabelAfterReceipt.sql");
        int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit", StringComparison.Ordinal);
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        string helper = sql.Substring(start, end - start);
        Assert.Contains("M320-CR-PRINT-", helper, StringComparison.Ordinal);
        Assert.Equal(2, Count(helper, "MES.usp_FVN_HandlingUnit_LabelPrintRequest"));
        Assert.DoesNotContain("SET @PrintId=NULL", helper, StringComparison.Ordinal);
        Assert.Contains("SET @SplitMode='PARTIAL'", helper, StringComparison.Ordinal);
        Assert.Contains("ELSE 'FINAL'", helper, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceiptLineGuardRequiresTheOriginalLabelRequestForEveryReceivedHu()
    {
        string sql = Read("320_MES_ComponentReceiptOriginalLabelAfterReceipt.sql");
        int start = sql.IndexOf("ALTER TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle", StringComparison.Ordinal);
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        string trigger = sql.Substring(start, end - start);
        Assert.Contains("p.LabelPrintId IS NULL", trigger, StringComparison.Ordinal);
        Assert.Contains("p.LabelSubjectType<>'HU'", trigger, StringComparison.Ordinal);
        Assert.Contains("p.LabelSubjectId<>i.ReceivedHandlingUnitId", trigger, StringComparison.Ordinal);
        Assert.Contains("p.PrintPurpose<>'ORIGINAL'", trigger, StringComparison.Ordinal);
        Assert.DoesNotContain("a.SplitMode='PARTIAL' AND", trigger, StringComparison.Ordinal);
    }

    [Fact]
    public void MigrationIsForwardOnlyAndDoesNotRewriteExistingReceiptRows()
    {
        string sql = Read("320_MES_ComponentReceiptOriginalLabelAfterReceipt.sql");
        Assert.Contains("MigrationVersion='303'", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='318'", sql, StringComparison.Ordinal);
        Assert.Contains("ALTER PROCEDURE", sql, StringComparison.Ordinal);
        Assert.Contains("ALTER TRIGGER", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE MES.FVN_ComponentReceiptLine", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM", sql, StringComparison.OrdinalIgnoreCase);
    }

    private static int Count(string value, string needle)
    {
        int count = 0, index = 0;
        while ((index = value.IndexOf(needle, index, StringComparison.Ordinal)) >= 0)
        {
            count++;
            index += needle.Length;
        }
        return count;
    }
}
