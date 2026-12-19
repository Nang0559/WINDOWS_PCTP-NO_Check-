using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Script chấm 14 hạng mục HU/FG phải chỉ đọc và phủ đủ hạng mục; tài liệu thứ tự kích hoạt thống nhất với cổng 300/313.</summary>
public sealed class HuFg14ItemReadinessContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ReadinessScriptIsReadOnly()
    {
        string sql = Read("HuFg14ItemReadiness_READONLY.sql");
        Assert.DoesNotMatch(new Regex(@"^\s*(INSERT|UPDATE|DELETE|MERGE|TRUNCATE|DROP|ALTER|CREATE)\s+(?!@)", RegexOptions.Multiline | RegexOptions.IgnoreCase), sql.Replace("INSERT @C", "").Replace("INSERT @R", ""));
        Assert.DoesNotContain("EXEC MES.usp_", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("EXEC MES.usp_FVN_HandlingUnit_SetMultiLotMode", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void ReadinessScriptCoversAllFourteenItems()
    {
        string sql = Read("HuFg14ItemReadiness_READONLY.sql");
        for (int item = 1; item <= 14; item++)
            Assert.Matches(new Regex(@"\(\s*" + item + @",\s*N'[IM]" + item.ToString("00") + "_"), sql);
        foreach (string needle in new[] { "60086", "61321", "ALLOW_FG", "ReaderScope='FG'", "LifecycleState<>''RETIRED''" })
            Assert.Contains(needle, sql, StringComparison.Ordinal);
    }

    [Fact]
    public void DocumentsKeepOneActivationOrder()
    {
        // FG_MANUAL_MERGE_WORKFLOW.md đã bị xóa (commit 8020f2c1, luồng ghép multi-lot FG cũ) nên không còn kiểm thứ tự kích hoạt trong file đó.
        string doc = Read("HU_FG_14_ITEM_READINESS.md");
        Assert.Contains("không đến từ migration 314", doc.Substring(doc.IndexOf("Ghi chú mục 6", StringComparison.Ordinal), 160), StringComparison.Ordinal);
        Assert.Contains("314", doc, StringComparison.Ordinal);
        Assert.Equal(14, Regex.Matches(doc, @"^\| (1[0-4]|[1-9]) \|", RegexOptions.Multiline).Count);
    }
}
