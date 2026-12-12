using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Chặn offset LOT V1 cứng (13/20/27 ký tự, Gear = [12]) quay lại trong mã C# của app.
    /// Chỉ các file tương thích V1 (danh sách bên dưới) được phép giữ; mọi chỗ khác phải đi qua LotContext / LotNoLayoutAmbient.
    /// Danh sách chi tiết: docs/LOT_FIXED_OFFSET_CONSUMER_INVENTORY.md.
    /// </summary>
    public sealed class LotFixedOffsetRegressionGuardTests
    {
        private static readonly Regex FixedOffset = new Regex(
            @"Substring\(\s*0\s*,\s*(13|20|27)\s*\)|Substring\(\s*12\s*,\s*1\s*\)|\.Length\s*==\s*27\b|\[12\]"
            + @"|LotCodeHelper\.(GetGearFromKey|GetGearPart|TryGetShiftFromLot)\(",
            RegexOptions.Compiled);

        // Đường dẫn tương đối so với thư mục PCTP/.
        private static readonly string[] V1CompatibilityFiles =
        {
            "Shared/Common/LotCodeHelper.cs",       // API V1 tương thích (BuildCandidateFinds, GetFullKey fallback)
            "Shared/Common/LotNoLayoutAmbient.cs",  // GetGenealogyKey fallback khi chưa có catalog
            "Shared/Helpers/QRCodeParser.cs",       // NormalizePrintedLotToken: nhánh V1 khi chưa có catalog
            "Shared/Common/LotContext.cs",          // GearOfKey/TryGetShift/TryGetFifoKey: fallback V1 chỉ khi chưa có catalog
            "Shared/Common/TemFccParseResult.cs"    // nhánh tương thích V1 khi Site chưa cài catalog
        };

        private static string FindAppRoot()
        {
            DirectoryInfo dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Shared")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "PCTP.QC.Tests")))
                    return Path.Combine(dir.FullName, "PCTP");
                dir = dir.Parent;
            }
            return null;
        }

        [Fact]
        public void No_fixed_V1_LOT_offsets_outside_the_V1_compatibility_files()
        {
            string root = FindAppRoot();
            Assert.True(root != null, "Không tìm thấy thư mục PCTP/ từ " + AppContext.BaseDirectory);

            var offenders = Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories)
                .Select(f => new { Full = f, Rel = f.Substring(root.Length + 1).Replace('\\', '/') })
                .Where(f => !f.Rel.StartsWith("obj/") && !f.Rel.StartsWith("bin/")
                            && !f.Rel.Contains("/obj/") && !f.Rel.Contains("/bin/")
                            && !f.Rel.EndsWith(".Designer.cs"))
                .Where(f => !V1CompatibilityFiles.Contains(f.Rel))
                .SelectMany(f => File.ReadAllLines(f.Full)
                    .Select((line, i) => new { f.Rel, Line = i + 1, Text = line }))
                .Where(x => !x.Text.TrimStart().StartsWith("//") && FixedOffset.IsMatch(x.Text))
                .Select(x => x.Rel + ":" + x.Line + "  " + x.Text.Trim())
                .ToList();

            Assert.True(offenders.Count == 0,
                "Offset LOT V1 cứng xuất hiện ngoài file tương thích. Dùng LotContext/LotNoLayoutAmbient:\n"
                + string.Join("\n", offenders));
        }
    }
}
