using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Migration 318 (thông báo NO_TRACK tiếng Việt, view/thủ tục chính sách) và kiểm tra ngoặc SQL động của migration 310.</summary>
public sealed class NoTrackVietnameseBlockMigration318Tests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void TriggerKeepsErrorCodeAndBlockConditionButSpeaksVietnamese()
    {
        string sql = Read("318_MES_NoTrackPolicyVisibilityAndVietnameseBlock.sql");
        int start = sql.IndexOf("ALTER TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack", StringComparison.Ordinal);
        Assert.True(start > 0);
        string trigger = sql.Substring(start);
        Assert.Contains("THROW 58820,@Msg,1", trigger, StringComparison.Ordinal);                                   // cùng mã lỗi với 188
        Assert.Contains("pm.TrackingMode='NO_TRACK'", trigger, StringComparison.Ordinal);                           // cùng điều kiện chặn
        Assert.Contains("CONVERT(date,SYSUTCDATETIME())", trigger, StringComparison.Ordinal);                       // cùng mốc ngày với 188
        Assert.Contains("Không thể gửi yêu cầu linh kiện sản xuất", trigger, StringComparison.Ordinal);
        Assert.Contains("ip.Description", trigger, StringComparison.Ordinal);                                       // tên linh kiện
        Assert.DoesNotContain("cannot be requested", trigger, StringComparison.Ordinal);
    }

    [Fact]
    public void ViewReportsPolicyForTodayAndForPlanDate()
    {
        string sql = Read("318_MES_NoTrackPolicyVisibilityAndVietnameseBlock.sql");
        foreach (string needle in new[] { "TrackingModeToday", "TrackingModeAtPlanDate", "HasNoTrackLeaf", "PolicyState", "BLOCKS_REQUEST", "NO_TRACK_AT_PLAN_DATE_ONLY", "PolicyReason" })
            Assert.Contains(needle, sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentDemand_ListNoTrack", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentDemand_ApplyNoTrackPolicy", sql, StringComparison.Ordinal);                // hướng dẫn xử lý nhu cầu sinh trước chính sách
    }

    [Fact]
    public void MigrationFilesDoNotCreateObjectsWithCreateOrAlter()
    {
        string sql = Regex.Replace(Read("318_MES_NoTrackPolicyVisibilityAndVietnameseBlock.sql"), @"/\*.*?\*/", " ", RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);                          // SQL Server 2016 RTM
    }

    /// <summary>Lỗi thật: thủ tục bọc của 310 thiếu một dấu ")" ở biểu thức HASHBYTES nên ALTER bị lỗi cú pháp (Msg 102, dòng 82).</summary>
    [Fact]
    public void Migration310EveryDynamicSqlLiteralHasBalancedParentheses()
    {
        string sql = Read("310_MES_HandlingUnitMultiLotComponentIssuePosting.sql");
        var bad = new List<string>();
        foreach (var (line, text) in DynamicLiterals(sql))
            if (text.Length > 300 && Balance(text) != 0)
                bad.Add("dòng " + line + ": lệch " + Balance(text));
        Assert.True(bad.Count == 0, "Chuỗi SQL động mất cân bằng ngoặc: " + string.Join("; ", bad));
        Assert.Contains("CONVERT(nvarchar(50),@Quantity))));", sql, StringComparison.Ordinal);
    }

    private static int Balance(string sql)
    {
        string s = Regex.Replace(sql, @"N?'(?:[^']|'')*'", "''");
        s = Regex.Replace(s, @"--[^\r\n]*", " ");
        s = Regex.Replace(s, @"/\*.*?\*/", " ", RegexOptions.Singleline);
        int depth = 0;
        foreach (char c in s) { if (c == '(') depth++; else if (c == ')') depth--; }
        return depth;
    }

    /// <summary>Các chuỗi N'...' (có '' thoát) kèm số dòng bắt đầu; trả về nội dung đã bỏ thoát.</summary>
    private static IEnumerable<(int Line, string Text)> DynamicLiterals(string sql)
    {
        int i = 0;
        while (i < sql.Length)
        {
            int open = sql.IndexOf("N'", i, StringComparison.Ordinal);
            if (open < 0) yield break;
            int j = open + 2;
            var sb = new StringBuilder();
            while (j < sql.Length)
            {
                if (sql[j] == '\'')
                {
                    if (j + 1 < sql.Length && sql[j + 1] == '\'') { sb.Append('\''); j += 2; continue; }
                    break;
                }
                sb.Append(sql[j]); j++;
            }
            int line = 1; for (int k = 0; k < open; k++) if (sql[k] == '\n') line++;
            yield return (line, sb.ToString());
            i = j + 1;
        }
    }
}
