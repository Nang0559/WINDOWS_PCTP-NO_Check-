using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Guard: the IFS map center no longer exposes the retired manual ComparePart reconciliation.</summary>
    public sealed class SalesPartCheckLegacyCompareOptionalTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void IFS_map_center_contains_only_SalesPart_and_customer_cross_reference_checks()
        {
            string repo = Read("IfsMapCenterRepository.source.cs");
            string form = Read("FormSalesPartCheck.source.cs");
            Assert.Contains("GetSalesPartStatus", repo);
            Assert.Contains("GetCustomerPartResolve", repo);
            Assert.DoesNotContain("GetComparePartReconcile", repo);
            Assert.DoesNotContain("vw_FVN_ComparePartReconcile", repo);
            Assert.DoesNotContain("ComparePartReconcileUnavailableException", repo);
            Assert.DoesNotContain("GetComparePartReconcile", form);
            Assert.DoesNotContain("Đối chiếu bảng cũ", form);
        }
    }
}
