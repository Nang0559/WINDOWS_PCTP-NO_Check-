using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards: Sales Part / Cross Reference stages in the IFS map center (migration 099).</summary>
    public sealed class IfsSalesPartMapHubContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_AddsPerSiteStages_WithoutTouchingExistingHubs()
        {
            string sql = Read("099_IfsSalesPartMapHub.source.sql");
            Assert.Contains("IF OBJECT_ID(N'MES.vw_FVN_IfsSalesMapHub', N'V') IS NULL", sql);
            Assert.Contains("CREATE VIEW MES.vw_FVN_IfsSalesMapHub", sql);
            Assert.Contains("N'ALTER VIEW'", sql);
            Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("N'SALES_PART'", sql);
            Assert.Contains("N'SALES_PART_CROSS_REF'", sql);
            Assert.Contains("GROUP BY s.SiteCode", sql);
            Assert.Contains("GROUP BY r.SiteCode", sql);
            Assert.DoesNotContain("ALTER VIEW MES.vw_FVN_IfsMapHub", sql);
            Assert.DoesNotContain("vw_FVN_IfsMasterMapHub", sql);
        }

        [Fact]
        public void MapCenter_ShowsBothStages_AndSurvivesMissingMigration()
        {
            string form = Read("FormIfsMapCenter.source.cs");
            Assert.Contains("Code = \"SALES_PART\"", form);
            Assert.Contains("Code = \"SALES_PART_CROSS_REF\"", form);
            Assert.Contains("_repository.GetSalesHub(_site)", form);
            Assert.Contains("salesHubError", form);
            Assert.Contains("new FormSalesPartCheck(site", form);
        }

        [Fact]
        public void Repository_ReadsOnlyThroughSiteScopedViews()
        {
            string repo = Read("IfsMapCenterRepository.source.cs");
            foreach (string view in new[] { "MES.vw_FVN_IfsSalesMapHub", "MES.vw_FVN_SalesPartStatus", "MES.vw_FVN_CustomerPartResolve", "MES.vw_FVN_ComparePartReconcile" })
                Assert.Contains(view, repo);
            Assert.Contains("public DataTable GetSalesHub(string siteCode)", repo);
        }

        [Fact]
        public void CheckForm_IsReadOnly()
        {
            string form = Read("FormSalesPartCheck.source.cs");
            Assert.Contains("IfsMapCenterRepository.HubFunctionCode", form);
            Assert.DoesNotContain("ExecuteNonQuery", form);
            Assert.DoesNotContain("INSERT ", form);
        }
    }
}
