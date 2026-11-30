using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract guards cho migration 091 (rev 2) và nơi duy nhất cấp Site: màn phân quyền.</summary>
public sealed class SiteAccessAdministrationContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Migration_IsAnSqlFile_GuardedAcrossBatches_AndUpgradesInPlace()
    {
        string sql = Read("091_SiteAccess.source.sql");
        Assert.Contains("SET NOEXEC ON", sql);            // THROW ở batch 1 không chặn batch 2
        Assert.Contains("SET NOEXEC OFF", sql);
        Assert.Contains("DROP PROCEDURE SEC.usp_Admin_SetSiteAccess;", sql);
        Assert.Contains("CREATE PROCEDURE SEC.usp_Admin_SetSiteAccess", sql);
        Assert.Contains("DROP FUNCTION SEC.fn_SiteAccess;", sql);
        Assert.Contains("CREATE FUNCTION SEC.fn_SiteAccess", sql);
        Assert.Contains("@Mode varchar(7)", sql);          // chữ ký rev 1 (@Granted bit) đã thay bằng GRANT / REVOKE / INHERIT
    }

    [Fact]
    public void Revoke_WritesAnExplicitDeny_WhenTheSiteWouldOtherwiseStayGranted()
    {
        string sql = Read("091_SiteAccess.source.sql");
        Match revoke = Regex.Match(sql, @"ELSE IF @Mode = 'REVOKE'(?<body>.*?)END\s+DECLARE @Granted", RegexOptions.Singleline);
        Assert.True(revoke.Success);
        Assert.Contains("IsGranted = 1", revoke.Groups["body"].Value);
        Assert.Contains("'SITE', @SiteCode, NULL, 0", revoke.Groups["body"].Value);   // IsAllowed = 0
        Assert.Contains("THROW 54922", sql);               // revoke không được báo thành công khi Site vẫn còn
        Assert.Contains("THROW 54918", sql);               // grant bị deny của vai trò chặn thì rollback, không báo thành công
    }

    [Fact]
    public void SystemAdmin_IsProtectedInEveryMode_AndRevokeNeverTouchesFunctionSpecificRows()
    {
        string sql = Read("091_SiteAccess.source.sql");
        Assert.Contains("@Mode <> 'GRANT' AND EXISTS", sql);
        Assert.Matches(@"DELETE SEC\.RoleDataScope\s+WHERE RoleId = CONVERT\(int, @TargetId\) AND FunctionCode IS NULL", sql);
        Assert.Matches(@"DELETE SEC\.UserDataScope\s+WHERE UserId = @TargetId AND FunctionCode IS NULL", sql);
        Assert.Contains("sp_getapplock", sql);
        Assert.Contains("BeforeJson", sql);
    }

    [Fact]
    public void SiteGrants_AreAdministeredOnlyThroughSecurityAdministration()
    {
        string repo = Read("SecurityAdministrationRepository.source.cs");
        Assert.Contains("SEC.usp_Admin_SetSiteAccess", repo);
        Assert.Contains("AdminFunction(targetType)", repo);
        Assert.Contains("\"ADMIN\"", repo);

        string form = Read("FormSecurityAdministration.source.cs");
        Assert.Contains("ChangeSite(\"ROLE\", \"GRANT\")", form);
        Assert.Contains("ChangeSite(\"USER\", \"GRANT\")", form);
        Assert.Contains("Site được phép (mọi chức năng)", form);
    }

    [Fact]
    public void WorkingSite_IsRevalidatedAgainstTheSessionOnEveryUse()
    {
        string ctx = Read("ISiteContext.source.cs");
        Assert.Contains("CanWorkInSite(active)", ctx);
        Assert.Contains("UnauthorizedAccessException", ctx);
    }
}
