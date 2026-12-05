using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// dbo.FVN_STOCKTP.SLCONLAI không còn là nguồn tồn: số lượng chỉ đổi qua MES.FVN_InventoryBalance
    /// (dbo.usp_FVN_PCTP_PostStockMovement). Test này chặn mã C# và SQL mới UPDATE cột đó, song song với trigger của migration 199.
    /// FVN_STOCKTP vẫn được ghi cho sổ đăng ký nhập (SLNHAP, SLSX, SATUS, NGAYNHAP...); các cột đó không bị chặn ở đây.
    /// Danh sách phụ thuộc còn lại: SQL/FVN_PCTP/05_MES/Migrations/INVENTORY_CANONICAL_CUTOVER_STATUS.md (mục STOCKTP retirement register).
    /// </summary>
    public sealed class StockTpQuantityRetirementGuardTests
    {
        private const string Target = @"(?:dbo\.)?FVN_STOCKTP|\{_writeTable\}|""\s*\+\s*_stockTable\s*\+\s*@?""";

        // UPDATE <bảng> SET ... SLCONLAI =   (bảng trực tiếp hoặc tên biến bảng của repository)
        private static readonly Regex DirectUpdate = new Regex(
            @"\bUPDATE\s+(?:" + Target + @")\s+SET\b[^;]*?\bSLCONLAI\s*=",
            RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.Compiled);

        // UPDATE <alias> SET ... SLCONLAI = ... FROM dbo.FVN_STOCKTP <alias>
        private static readonly Regex AliasUpdate = new Regex(
            @"\bUPDATE\s+\w+\s+SET\b[^;]*?\bSLCONLAI\s*=[^;]*?\bFROM\s+(?:dbo\.)?FVN_STOCKTP\b",
            RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.Compiled);

        private static string FindRepoRoot()
        {
            DirectoryInfo dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Shared")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "PCTP.QC.Tests")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "SQL")))
                    return dir.FullName;
                dir = dir.Parent;
            }
            throw new DirectoryNotFoundException("Không tìm thấy thư mục gốc repository từ " + AppContext.BaseDirectory);
        }

        private static string StripCSharpComments(string text)
        {
            text = Regex.Replace(text, @"/\*.*?\*/", string.Empty, RegexOptions.Singleline);
            return Regex.Replace(text, @"(?m)^\s*//.*$", string.Empty);
        }

        private static string StripSqlComments(string text)
        {
            text = Regex.Replace(text, @"/\*.*?\*/", string.Empty, RegexOptions.Singleline);
            return Regex.Replace(text, @"(?m)--.*$", string.Empty);
        }

        private static bool IsExcluded(string path)
        {
            string p = path.Replace('\\', '/');
            return p.Contains("/obj/") || p.Contains("/bin/");
        }

        [Fact]
        public void No_csharp_statement_updates_FVN_STOCKTP_SLCONLAI()
        {
            string root = Path.Combine(FindRepoRoot(), "PCTP");
            var offenders = new List<string>();
            foreach (string file in Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories))
            {
                if (IsExcluded(file)) continue;
                string code = StripCSharpComments(File.ReadAllText(file));
                if (DirectUpdate.IsMatch(code) || AliasUpdate.IsMatch(code))
                    offenders.Add(file.Substring(root.Length + 1).Replace('\\', '/'));
            }
            Assert.True(offenders.Count == 0,
                "SLCONLAI của FVN_STOCKTP không còn ghi trực tiếp; dùng StockMovementService / usp_FVN_PCTP_PostStockMovement. Vi phạm: "
                + string.Join(", ", offenders));
        }

        [Fact]
        public void No_sql_script_updates_FVN_STOCKTP_SLCONLAI()
        {
            string root = Path.Combine(FindRepoRoot(), "SQL");
            var offenders = new List<string>();
            foreach (string file in Directory.EnumerateFiles(root, "*.sql", SearchOption.AllDirectories))
            {
                string p = file.Replace('\\', '/');
                if (p.Contains("/Rollback/") || p.Contains("/LegacyCandidates/")) continue;   // tham chiếu lịch sử, không chạy trên DB đích
                string sql = StripSqlComments(File.ReadAllText(file));
                if (DirectUpdate.IsMatch(sql) || AliasUpdate.IsMatch(sql))
                    offenders.Add(file.Substring(root.Length + 1).Replace('\\', '/'));
            }
            Assert.True(offenders.Count == 0, "Script SQL ghi SLCONLAI của FVN_STOCKTP: " + string.Join(", ", offenders));
        }

        [Fact]
        public void Guard_regex_still_detects_the_removed_statements()
        {
            Assert.True(DirectUpdate.IsMatch("UPDATE dbo.FVN_STOCKTP SET SLXUAT = 1, SLCONLAI = ISNULL(SLCONLAI,0) - @sl WHERE LOT = @lot"));
            Assert.True(DirectUpdate.IsMatch("UPDATE {_writeTable}\n SET SLCONLAI = 0"));
            Assert.True(AliasUpdate.IsMatch("UPDATE s SET s.SLCONLAI = 1 FROM dbo.FVN_STOCKTP s WHERE s.LOT = 'x'"));
            // sổ đăng ký nhập vẫn được phép
            Assert.False(DirectUpdate.IsMatch("UPDATE dbo.FVN_STOCKTP SET SLNHAP = ISNULL(SLNHAP,0) + @sl, SATUS = @status WHERE LOT = @lot"));
            Assert.False(DirectUpdate.IsMatch("UPDATE dbo.FVN_STOCKTP SET slconlaitmp = 5 WHERE LOT = 'x'"));
        }

        [Fact]
        public void Quantity_fence_migration_exists_and_is_registered()
        {
            string dir = Path.Combine(FindRepoRoot(), "SQL", "FVN_PCTP", "05_MES", "Migrations");
            string sql = File.ReadAllText(Path.Combine(dir, "199_MES_StockTpQuantityColumnFence.sql"));
            Assert.Contains("TR_FVN_STOCKTP_NoQuantityWrite", sql, StringComparison.Ordinal);
            Assert.Contains("INSERT MES.FVN_SchemaMigration", sql, StringComparison.Ordinal);
            Assert.True(File.Exists(Path.Combine(dir, "Rollback", "199_ROLLBACK.sql")));
        }
    }
}
