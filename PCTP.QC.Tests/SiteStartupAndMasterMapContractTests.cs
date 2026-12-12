using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source-contract guards (WinForms / SQL Server không chạy trong project test này):
    /// 1) mở phần mềm KHÔNG được hiện hộp thoại chọn Site (Site theo quyền tài khoản, hỏi một lần khi một chức năng thực sự cần);
    /// 2) Nhà cung cấp / Khách hàng là dữ liệu dùng chung (không có Site) và có thẻ riêng ở Trung tâm đồng bộ &amp; Map IFS.
    /// </summary>
    public sealed class SiteStartupAndMasterMapContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ActiveSiteStore_NoPromptScope_ReturnsBeforeTheResolverIsCalled()
        {
            string src = Read("ISiteContext.source.cs");
            int quiet = src.IndexOf("if (_quietDepth > 0) return null;", StringComparison.Ordinal);
            int resolver = src.IndexOf("string chosen = resolver(functionCode);", StringComparison.Ordinal);
            Assert.True(quiet > 0 && resolver > quiet, "NoPrompt phải chặn trước khi gọi Resolver (hộp thoại).");
            Assert.Contains("throw new SiteNotSelectedException(", src);
        }

        [Fact]
        public void SitePreference_IsKeyedByUser_NotByMachine()
        {
            string src = Read("ISiteContext.source.cs");
            Assert.Contains("public static string Load(string userName)", src);
            Assert.Contains("public static void Save(string userName, string siteCode)", src);
        }

        [Theory]
        [InlineData("WarehouseDashboardBar.source.cs")]
        [InlineData("WmsWorklistBar.source.cs")]
        [InlineData("WmsFgHomePanel.source.cs")]
        public void HomeWidgets_LoadSiteScopedNumbers_WithoutPrompting(string fixture)
        {
            Assert.Contains("using (ActiveSiteStore.NoPrompt())", Read(fixture));
        }

        [Fact]
        public void RoleInsightPanel_BuildsFilterBar_WithoutThrowingWhenNoSiteSelected()
        {
            // Panel được dựng ngay khi mở phần mềm. Tài khoản nhiều Site chưa chọn Site thì AppSettingsSiteContext.SiteCode ném
            // SiteNotSelectedException, nên BuildFilterBar chỉ được đọc ActiveSiteStore.Current (không ném).
            string src = Read("WmsRoleInsightPanel.source.cs");
            Match build = Regex.Match(src, @"private void BuildFilterBar\(\)(?<body>.*?)\n        }", RegexOptions.Singleline);
            Assert.True(build.Success);
            Assert.DoesNotContain("AppSettingsSiteContext", build.Groups["body"].Value);
            Match label = Regex.Match(src, @"private void UpdateSiteLabel\(\)(?<body>.*?)\n        }", RegexOptions.Singleline);
            Assert.True(label.Success);
            Assert.Contains("ActiveSiteStore.Current", label.Groups["body"].Value);
            Assert.DoesNotContain("AppSettingsSiteContext", label.Groups["body"].Value);
        }

        [Fact]
        public void Startup_NeverCallsThePickSiteDialog()
        {
            string menu = Read("Main_APP.Menu.source.cs");
            Match ensure = Regex.Match(menu, @"private void EnsureActiveSite\(\)(?<body>.*?)\n        }", RegexOptions.Singleline);
            Assert.True(ensure.Success);
            Assert.DoesNotContain("PickSite(", ensure.Groups["body"].Value);
            Assert.Contains("SitePreferenceStore.Load(", ensure.Groups["body"].Value);
        }

        [Fact]
        public void MasterMapHub_IsGlobal_AndReadOnly()
        {
            string sql = Read("090_IfsMasterMapHub.source.sql");
            Assert.Contains("CREATE OR ALTER VIEW MES.vw_FVN_IfsMasterMapHub", sql);
            Assert.Contains("CAST(NULL AS nvarchar(30)) AS SiteCode", sql);
            Assert.Contains("N'SUPPLIER'", sql);
            Assert.Contains("N'CUSTOMER'", sql);
            Assert.DoesNotMatch(@"(?i)\b(INSERT|UPDATE|DELETE)\s+(INTO\s+)?(IFS|MES|dbo)\.", Regex.Replace(sql, @"(?s)IF NOT EXISTS \(SELECT 1 FROM MES\.FVN_SchemaMigration.*?GO", string.Empty));
        }
    }
}
