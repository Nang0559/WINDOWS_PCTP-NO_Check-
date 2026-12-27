using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract guards: Site theo chứng từ (ActiveSiteStore.UseSite), Hàng chờ giao đa Site, khách hàng theo Site (092).</summary>
public sealed class SiteScopePerDocumentContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path).Replace("\r\n", "\n");
    }

    /// <summary>Máy chủ SQL của dự án là SQL Server 2016 (README): không có CREATE OR ALTER (cần 2016 SP1) và EXEC() không gọi hàm trực tiếp.</summary>
    [Theory]
    [InlineData("089_IfsCustomer.source.sql")]
    [InlineData("091_SiteAccess.source.sql")]
    [InlineData("092_CustomerMapPerSite.source.sql")]
    [InlineData("101_StockPart.source.sql")]
    [InlineData("117_QrChangeTime.source.sql")]
    public void Migrations_UseOnlySyntaxThatRunsOnSqlServer2016Rtm(string file)
    {
        string sql = Regex.Replace(Read(file), @"/\*.*?\*/", string.Empty, RegexOptions.Singleline);
        sql = Regex.Replace(sql, @"--[^\n]*", string.Empty);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotMatch(@"EXEC\s*\(\s*N?'[^']*'\s*\+\s*\w+\(", sql);            // EXEC(N'...' + QUOTENAME(@x)) là lỗi cú pháp
        Assert.DoesNotContain("STRING_AGG", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DROP IF EXISTS", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotMatch(@"\bTRIM\s*\(", Regex.Replace(sql, @"(?i)[LR]TRIM\s*\(", string.Empty));   // TRIM() cần SQL Server 2017
    }

    [Fact]
    public void UseSite_ChecksViewAndSiteScopeBeforeOpening_AndWinsOverTheSessionSite()
    {
        string ctx = Read("ISiteContext.source.cs");
        Match use = Regex.Match(ctx, @"public static IDisposable UseSite\(.*?\n        \}\n", RegexOptions.Singleline);
        Assert.True(use.Success);
        string body = use.Value;
        Assert.Contains("HasPermission(function, \"VIEW\")", body);
        Assert.Contains("HasDataScope(function, \"SITE\", site, site)", body);
        Assert.True(body.IndexOf("UnauthorizedAccessException", StringComparison.Ordinal) < body.IndexOf("_scopes.Add(", StringComparison.Ordinal),
            "Quyền phải được kiểm TRƯỚC khi mở phạm vi.");
        Assert.Contains("[ThreadStatic]", ctx);
        Assert.Contains("string scoped = ScopedSite;", ctx);            // Resolve: Site chứng từ thắng Site phiên
        Assert.Contains("public static Func<IDisposable> CaptureScope()", ctx);
    }

    [Fact]
    public void PendingShipping_ReadsEveryPermittedSite_AndCancelsInsideTheRowsSite()
    {
        string form = Read("FormHangChoGiao.source.cs");
        Assert.Contains("FvnSiteDirectory.ForFunction(Function, false)", form);
        Assert.Contains("using (ActiveSiteStore.UseSite(site, Function))", form);
        Assert.Matches(@"using \(ActiveSiteStore\.UseSite\(site, Function\)\)\s+result = _exportService\.CancelChoGiao", form);
        Assert.Contains("HeaderText = \"Site\"", form);
    }

    [Fact]
    public void Migration092_DropsTheOldPrimaryKeyBeforeCopyingRowsToEverySite_AndStopsOnFailure()
    {
        string sql = Read("092_CustomerMapPerSite.source.sql");
        int drop = sql.IndexOf("IF @pk IS NOT NULL EXEC(@dropPk);", StringComparison.Ordinal);
        int copy = sql.IndexOf("INSERT MES.FVN_CustomerMap (SiteCode", StringComparison.Ordinal);
        int addPk = sql.IndexOf("PRIMARY KEY (SiteCode, CustomerNo)", StringComparison.Ordinal);
        Assert.True(drop > 0 && copy > drop, "Phải bỏ PK cũ (CustomerNo) trước khi nhân bản dòng cho từng Site, nếu không trùng khóa.");
        Assert.True(addPk > copy);
        int catchAt = sql.IndexOf("BEGIN CATCH", StringComparison.Ordinal);
        Assert.True(sql.IndexOf("SET NOEXEC ON;   -- skip", catchAt, StringComparison.Ordinal) > catchAt);   // không để các batch sau báo lỗi dây chuyền
    }

    [Fact]
    public void CustomerMap_IsPerSite_InSqlRepositoryAndForm()
    {
        string sql = Read("092_CustomerMapPerSite.source.sql");
        Assert.Contains("PRIMARY KEY (SiteCode, CustomerNo)", sql);
        Assert.Contains("SET NOEXEC ON", sql);
        Assert.Contains("CROSS JOIN dbo.FVN_PCTPSite s", sql);                       // 089 giữ nguyên hành vi: nhân bản cho mọi Site
        Assert.Contains("SiteCode = @SiteCode AND ConfigKey = @ConfigKey", sql);       // delivery profile duy nhất TRONG Site
        Assert.DoesNotContain("WHERE ConfigKey = @ConfigKey AND IsActive = 1 AND CustomerNo", sql);

        string repo = Read("IfsMapCenterRepository.source.cs");
        Assert.Contains("DataTable GetCustomerSetup(string siteCode);", repo);
        Assert.Contains("DemandActionAndScope(HubFunctionCode, \"EDIT\", \"SITE\", site, site)", repo);
        Assert.Contains("\"@SiteCode\"", repo);

        Assert.Contains("new FormCustomerIfsMap(site)", Read("FormIfsMapCenter.source.cs"));
        Assert.Contains("_repository.SaveCustomerMap(_site,", Read("FormCustomerIfsMap.source.cs"));

        string svc = Read("FgFlowService.source.cs");
        Assert.Contains("WHERE SiteCode = @SiteCode AND MapIsActive = 1", svc);
        Assert.Contains("DemandActionAndScope(Function, \"VIEW\", \"SITE\", site, site)", svc);
    }
}
