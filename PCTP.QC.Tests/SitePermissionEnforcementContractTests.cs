using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards (WinForms / SQL Server không chạy trong project test này) cho nguyên tắc:
/// "mọi Site đều có đủ chức năng; QUYỀN quyết định tài khoản nào được làm gì ở Site nào".
/// </summary>
public sealed class SitePermissionEnforcementContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Theory]
    [InlineData("Main_APP.source.cs")]
    [InlineData("Main_APP.Menu.source.cs")]
    public void Shell_DoesNotDeriveTheWorkingSiteFromOneRepresentativeFunction(string fixture)
    {
        string src = Read(fixture);
        Assert.DoesNotMatch(@"Candidates\(\s*session\s*,\s*""WAREHOUSE\.STOCK_VIEW""", src);
        Assert.Contains("CandidatesAcrossFunctions(", src);
    }

    [Theory]
    [InlineData("WarehouseService.source.cs")]
    [InlineData("RackService.source.cs")]
    public void ScopeGuards_NeverPassANullSite(string fixture)
    {
        // site = null chỉ khớp scope không có SiteCode -> kho trùng tên ở Site khác lọt qua, hoặc scope theo Site bị từ chối sai.
        Assert.DoesNotMatch(@"Demand(?:ActionAnd)?Scope\([^;]*,\s*null\s*\)\s*;", Read(fixture));
    }

    [Fact]
    public void SiteSetup_ListUsageAndSave_AreSiteScoped()
    {
        string src = Read("SiteSetupRepository.source.cs");
        Assert.DoesNotContain("AuthorizationGuard.Demand(FunctionCode, \"EDIT\")", src);
        Assert.Contains("DemandActionAndScope(FunctionCode, \"EDIT\", \"SITE\", site, site)", src);
        Assert.Contains("DemandScope(FunctionCode, \"SITE\", site, site)", src);
        Assert.Contains("HasDataScope(FunctionCode, \"SITE\", site, site)", src);
    }
}
