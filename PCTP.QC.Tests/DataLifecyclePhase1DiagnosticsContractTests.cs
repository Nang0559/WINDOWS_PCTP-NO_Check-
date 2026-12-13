using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Giai đoạn 1 của vòng đời dữ liệu chỉ được ĐỌC: các script chẩn đoán không được ghi dữ liệu hay đổi cấu trúc.</summary>
public sealed class DataLifecyclePhase1DiagnosticsContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    private static string StripComments(string sql)
    {
        string noBlock = Regex.Replace(sql, @"/\*.*?\*/", " ", RegexOptions.Singleline);
        string noLine = Regex.Replace(noBlock, @"--[^\r\n]*", " ");
        return Regex.Replace(noLine, @"N?'(?:[^']|'')*'", "''");   // chuỗi ký tự có thể chứa lệnh minh họa (ví dụ gợi ý ALTER TABLE)
    }

    [Theory]
    [InlineData("DataLifecycle_DependencyAudit.sql")]
    [InlineData("DataLifecycle_LedgerReconcile.sql")]
    [InlineData("HandlingUnitContent_ReaderWriterInventory_READONLY.sql")]
    public void DiagnosticsDoNotChangeSchemaOrBusinessData(string file)
    {
        string sql = StripComments(Read(file));
        foreach (string verb in new[] { "DROP", "ALTER", "CREATE", "TRUNCATE", "MERGE", "GRANT", "DELETE", "DBCC" })
            Assert.False(Regex.IsMatch(sql, @"\b" + verb + @"\b", RegexOptions.IgnoreCase), file + " chứa " + verb);
        // INSERT chỉ vào biến bảng (@x); UPDATE chỉ trên biến bảng @Cand qua bí danh c.
        foreach (Match m in Regex.Matches(sql, @"\bINSERT\s+(?:INTO\s+)?(\S+)", RegexOptions.IgnoreCase))
            Assert.StartsWith("@", m.Groups[1].Value);
        foreach (Match m in Regex.Matches(sql, @"\bUPDATE\s+(\S+)\s+SET\s+(\S+)", RegexOptions.IgnoreCase))
            Assert.Equal("c", m.Groups[1].Value);
    }

    [Fact]
    public void LedgerReconcileListsTheBranchMigrationsAndExcludesDiagnostics()
    {
        string sql = Read("DataLifecycle_LedgerReconcile.sql");
        Assert.True(Regex.Matches(sql, @"^\s*\('\d+[A-Za-z]?',N'", RegexOptions.Multiline).Count > 250, "Danh sách migration của nhánh quá ngắn.");
        Assert.DoesNotContain("PRECHECK_READONLY", sql.Substring(sql.IndexOf("INSERT @Branch", StringComparison.Ordinal)), StringComparison.Ordinal);
        Assert.Contains("InBranchNotInLedger", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void DependencyAuditCoversEveryRemainingGateAItem()
    {
        string sql = Read("DataLifecycle_DependencyAudit.sql");
        foreach (string needle in new[]
                 {
                     "sys.sql_expression_dependencies",   // view / procedure / function phụ thuộc
                     "sys.sql_modules",                    // dynamic SQL (khớp theo tên)
                     "sys.synonyms", "sys.servers",        // synonym, linked server
                     "referenced_database_name",           // tham chiếu chéo database
                     "sys.triggers",                       // trigger DML
                     "delete_referential_action",          // cascade
                     "sys.identity_columns",               // cạn khóa số
                     "is_tracked_by_cdc", "temporal_type"  // tính năng chặn di chuyển vật lý
                 })
            Assert.Contains(needle, sql, StringComparison.Ordinal);
    }
}
