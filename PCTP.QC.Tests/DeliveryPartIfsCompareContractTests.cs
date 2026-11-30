using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards for migration 098 and the IFS-first part check in DocQRRepository.KiemTraTemMa.</summary>
    public sealed class DeliveryPartIfsCompareContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_ChecksMembershipAndNeverTakesTopOne()
        {
            string sql = Read("098_DeliveryPartIfsCompare.source.sql");
            Assert.Contains("'NOT_FOUND'", sql);
            Assert.Contains("'MATCH'", sql);
            Assert.Contains("'MISMATCH'", sql);
            Assert.DoesNotContain("TOP 1", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("x.IsPresentInIfs = 1", sql);
            Assert.Contains("sp.IsPresentInIfs = 1", sql);
            Assert.Contains("x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo", sql);
        }

        [Fact]
        public void Migration_IsReadOnly_AndRequires097()
        {
            string sql = Read("098_DeliveryPartIfsCompare.source.sql");
            Assert.Contains("MigrationVersion = '097'", sql);
            Assert.DoesNotContain("UPDATE ", sql);
            Assert.DoesNotContain("DELETE ", sql);
            Assert.DoesNotContain("tbl_QR_ComparePart SET", sql);
        }

        [Fact]
        public void KiemTraTemMa_UsesIfsOnlyInIfsMode_AndFallsBackToLegacy()
        {
            string src = Read("DocQRRepository.source.cs");
            Assert.Contains("PCTP.DeliveryPartCompare", src);
            Assert.Contains("MES.fn_FVN_DeliveryPartCheck", src);
            int ifs = src.IndexOf("CheckDeliveryPartWithIfs(maHvn, maFcc)", StringComparison.Ordinal);
            int legacy = src.IndexOf("FROM tbl_QR_ComparePart", StringComparison.Ordinal);
            Assert.True(ifs > 0 && legacy > ifs, "IFS check must run before the legacy ComparePart lookup.");
        }
    }
}
