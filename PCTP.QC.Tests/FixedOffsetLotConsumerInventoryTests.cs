using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Guard cho cổng LegacyConsumersMigrated: mọi file C# còn dùng offset LOT cứng (12/13/20/27/28,
    /// LEN_HEAD_FIXED, [12]) phải nằm trong danh sách đã rà soát bên dưới. File mới dùng offset cứng
    /// làm test đỏ, buộc dev đi qua LotContext / LotNoLayoutAmbient hoặc cập nhật inventory có chủ đích.
    /// Danh sách đầy đủ + lý do: docs/PCTP_LOT_FIXED_OFFSET_CONSUMER_INVENTORY.md
    /// </summary>
    public sealed class FixedOffsetLotConsumerInventoryTests
    {
        private static readonly Regex Pattern = new Regex(
            @"LEN_HEAD_FIXED|Substring\(\s*0\s*,\s*(12|13|20)\s*\)|\.Length\s*(==|>=)\s*(13|20|27|28)\b|\[12\]",
            RegexOptions.Compiled);

        // Đã rà soát: V1-fallback có kiểm soát (chỉ khi chưa có catalog) hoặc không liên quan LOT.
        private static readonly HashSet<string> Reviewed = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "PCTP/Shared/Common/LotCodeHelper.cs",                               // định nghĩa V1 + bridge
            "PCTP/Shared/Common/LotContext.cs",                                  // V1Compat
            "PCTP/Shared/Common/LotNoLayoutAmbient.cs",                          // V1 fallback khi chưa catalog
            "PCTP/Shared/Common/TemFccParseResult.cs",                           // legacy short-token khi chưa catalog
            "PCTP/Shared/Helpers/QRCodeParser.cs",                               // V1 fallback khi chưa catalog
            "PCTP/Modules/GiaoHangKhach/Services/DocQRScanEngine.cs",            // legacy short-token khi chưa catalog
            "PCTP/Modules/GiaoHangKhach/Repositories/PhieuKhoRepository.cs",     // chỉ còn LEN_HEAD_FIXED ở chỗ khác; TrimToCanonicalOrV1
            "PCTP/Modules/GiaoHangKhach/Repositories/PhieuLotRepository.cs",     // fullKeyLen cho khóa V1 tương thích
            "PCTP/Modules/KhoCore/Repositories/BulkStockSlotRepository.cs",      // false positive: Substring GUID cho maPhieu
        };

        [Fact]
        public void No_unreviewed_file_uses_fixed_lot_offsets()
        {
            string root = FindRepositoryRoot();
            var offenders = new List<string>();
            foreach (string file in Directory.EnumerateFiles(Path.Combine(root, "PCTP"), "*.cs", SearchOption.AllDirectories))
            {
                string rel = file.Substring(root.Length + 1).Replace('\\', '/');
                if (rel.Contains("/obj/") || rel.Contains("/bin/")) continue;
                if (Reviewed.Contains(rel)) continue;
                foreach (string line in File.ReadLines(file, Encoding.UTF8))
                {
                    string t = line.TrimStart();
                    if (t.StartsWith("//", StringComparison.Ordinal) || t.StartsWith("*", StringComparison.Ordinal)) continue;
                    if (Pattern.IsMatch(line)) { offenders.Add(rel); break; }
                }
            }
            Assert.True(offenders.Count == 0,
                "File dùng offset LOT cứng chưa được rà soát (dùng LotContext/LotNoLayoutAmbient hoặc cập nhật inventory): "
                + string.Join(", ", offenders));
        }

        [Fact]
        public void Phieu_kho_repository_no_longer_truncates_lot_to_fixed_20()
        {
            string root = FindRepositoryRoot();
            string src = File.ReadAllText(Path.Combine(root, "PCTP/Modules/GiaoHangKhach/Repositories/PhieuKhoRepository.cs"));
            Assert.DoesNotContain("TrimTo(part.Substring(0, separator).Trim(), LotCodeHelper.LEN_HEAD_FIXED)", src);
            Assert.DoesNotContain("TrimTo(row[\"LOT\"]?.ToString(), LotCodeHelper.LEN_HEAD_FIXED)", src);
            Assert.Contains("TrimToCanonicalOrV1", src);
        }

        private static string FindRepositoryRoot()
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Modules")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "PCTP.QC.Tests")))
                    return dir.FullName;
                dir = dir.Parent;
            }
            Assert.Fail("Repository root not found above " + AppContext.BaseDirectory);
            return string.Empty;
        }
    }
}
