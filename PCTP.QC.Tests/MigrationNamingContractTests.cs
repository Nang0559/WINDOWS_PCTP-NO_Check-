using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class MigrationNamingContractTests
    {
        private static readonly Regex Name = new Regex(@"^(\d{3}[A-Za-z]?)_[A-Za-z0-9_]+\.sql$");

        private static string[] Files()
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null && !Directory.Exists(Path.Combine(dir.FullName, "SQL", "FVN_PCTP")))
                dir = dir.Parent;
            Assert.NotNull(dir);
            return Directory.GetFiles(Path.Combine(dir!.FullName, "SQL", "FVN_PCTP", "05_MES", "Migrations"), "*.sql")
                .Select(f => Path.GetFileName(f)!).ToArray();
        }

        [Fact]
        public void Every_migration_file_follows_the_naming_pattern()
        {
            var bad = Files().Where(f => !Name.IsMatch(f)).ToArray();
            Assert.True(bad.Length == 0, "Sai quy ước tên: " + string.Join(", ", bad));
        }

        [Fact]
        public void Every_migration_number_is_used_by_one_file()
        {
            var dups = Files().Where(f => Name.IsMatch(f))
                .GroupBy(f => Name.Match(f).Groups[1].Value.ToUpperInvariant())
                .Where(g => g.Count() > 1).Select(g => string.Join(" | ", g)).ToArray();
            Assert.True(dups.Length == 0, "Trùng số: " + string.Join("; ", dups));
        }

        [Fact]
        public void Former_335_412_413_collisions_are_explicitly_suffixed()
        {
            var versions = Files().Where(f => Name.IsMatch(f))
                .Select(f => Name.Match(f).Groups[1].Value.ToUpperInvariant()).ToArray();

            foreach (var required in new[] { "335A", "335B", "412A", "412B", "413A", "413B" })
                Assert.Contains(required, versions);

            Assert.DoesNotContain("335", versions);
            Assert.DoesNotContain("412", versions);
            Assert.DoesNotContain("413", versions);
        }
    }
}
