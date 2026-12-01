using System.Linq;
using PCTP.Security;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Quy tắc phạm vi dữ liệu duy nhất: quyền SITE bao trùm AREA/DEPARTMENT/WAREHOUSE/LINE/PROCESS trong Site đó;
/// danh sách riêng của một chiều thu hẹp quyền; deny Site chặn mọi chiều con; không có quyền SITE thì không cascade.
/// </summary>
public sealed class UserSessionSiteScopeCascadeTests
{
    private const string F = "MES.PRODUCTION_EXECUTION";

    private static UserDataScope Sc(string type, string value, string site = null, bool allowed = true, string source = "ROLE") =>
        new UserDataScope { ScopeSource = source, FunctionCode = F, ScopeType = type, ScopeValue = value, SiteCode = site, IsAllowed = allowed };

    private static UserSession S(params UserDataScope[] scopes) =>
        new UserSession(1, "u", "U", "E1", false, new[] { new UserPermission { FunctionCode = F, ActionCode = "VIEW", IsAllowed = true } }, scopes);

    [Theory]
    [InlineData("AREA")]
    [InlineData("DEPARTMENT")]
    [InlineData("WAREHOUSE")]
    [InlineData("LINE")]
    [InlineData("PROCESS")]
    public void Site_grant_covers_every_child_dimension_of_that_site_only(string type)
    {
        var s = S(Sc("SITE", "FVN"));
        Assert.True(s.HasDataScope(F, type, "X", "FVN"));
        Assert.False(s.HasDataScope(F, type, "X", "HVN"));
        Assert.False(s.HasDataScope(F, type, "X", null));
    }

    [Fact]
    public void Area_allow_list_limits_map_to_the_assigned_area()
    {
        var s = S(Sc("SITE", "FVN"), Sc("AREA", "PART", "FVN"));
        var areas = s.ResolveScopeValues(F, "AREA", "FVN");
        Assert.False(areas.Unrestricted);
        Assert.True(areas.Contains("PART"));
        Assert.False(areas.Contains("WIP"));
        Assert.True(s.HasDataScope(F, "AREA", "PART", "FVN"));
        Assert.False(s.HasDataScope(F, "AREA", "FG", "FVN"));
    }

    [Fact]
    public void OWN_is_never_granted_by_a_site_scope() => Assert.False(S(Sc("SITE", "FVN")).HasDataScope(F, "OWN", "E9", "FVN"));

    [Fact]
    public void One_user_can_hold_several_sites()
    {
        var s = S(Sc("SITE", "FVN"), Sc("SITE", "HVN"));
        Assert.True(s.HasDataScope(F, "WAREHOUSE", "W", "FVN"));
        Assert.True(s.HasDataScope(F, "WAREHOUSE", "W", "HVN"));
        Assert.False(s.HasDataScope(F, "WAREHOUSE", "W", "YMVN"));
    }

    [Fact]
    public void A_dimension_list_narrows_only_that_dimension_at_that_site()
    {
        var s = S(Sc("SITE", "FVN"), Sc("SITE", "HVN"), Sc("DEPARTMENT", "SMT", "FVN"));
        Assert.True(s.HasDataScope(F, "DEPARTMENT", "SMT", "FVN"));
        Assert.False(s.HasDataScope(F, "DEPARTMENT", "ASSY", "FVN"));
        Assert.True(s.HasDataScope(F, "DEPARTMENT", "ASSY", "HVN"));
        Assert.True(s.HasDataScope(F, "WAREHOUSE", "W", "FVN"));
    }

    [Fact]
    public void Explicit_value_deny_is_not_a_narrowing_list()
    {
        var s = S(Sc("SITE", "FVN"), Sc("WAREHOUSE", "W9", "FVN", allowed: false));
        Assert.False(s.HasDataScope(F, "WAREHOUSE", "W9", "FVN"));
        Assert.True(s.HasDataScope(F, "WAREHOUSE", "W1", "FVN"));
    }

    [Fact]
    public void Site_deny_blocks_child_dimensions_even_with_ALL()
    {
        var s = S(Sc("ALL", "*"), Sc("SITE", "HVN", allowed: false));
        Assert.False(s.HasDataScope(F, "SITE", "HVN", "HVN"));
        Assert.False(s.HasDataScope(F, "WAREHOUSE", "W", "HVN"));
        Assert.True(s.HasDataScope(F, "WAREHOUSE", "W", "FVN"));
        var r = s.ResolveScopeValues(F, "DEPARTMENT", "HVN");
        Assert.False(r.Unrestricted);
        Assert.Empty(r.Values);
    }

    [Fact]
    public void Department_only_user_does_not_get_site_or_warehouse()
    {
        var s = S(Sc("DEPARTMENT", "SMT", "FVN"));
        Assert.True(s.HasDataScope(F, "DEPARTMENT", "SMT", "FVN"));
        Assert.False(s.HasDataScope(F, "SITE", "FVN", "FVN"));
        Assert.False(s.HasDataScope(F, "WAREHOUSE", "W", "FVN"));
    }

    [Fact]
    public void A_user_policy_is_the_complete_allow_list()
    {
        var s = S(Sc("SITE", "HVN"), Sc("SITE", "FVN", source: "USER"));
        Assert.True(s.HasDataScope(F, "DEPARTMENT", "X", "FVN"));
        Assert.False(s.HasDataScope(F, "DEPARTMENT", "X", "HVN"));
    }

    [Fact]
    public void ResolveScopeValues_agrees_with_HasDataScope()
    {
        var narrowed = S(Sc("SITE", "FVN"), Sc("DEPARTMENT", "SMT", "FVN"));
        var r = narrowed.ResolveScopeValues(F, "DEPARTMENT", "FVN");
        Assert.False(r.Unrestricted);
        Assert.Equal(new[] { "SMT" }, r.Values.ToArray());
        foreach (var v in new[] { "SMT", "ASSY", "QC" })
            Assert.Equal(narrowed.HasDataScope(F, "DEPARTMENT", v, "FVN"), r.Contains(v));

        Assert.True(S(Sc("SITE", "FVN")).ResolveScopeValues(F, "DEPARTMENT", "FVN").Unrestricted);
        Assert.True(S(Sc("DEPARTMENT", "*", "FVN")).ResolveScopeValues(F, "DEPARTMENT", "FVN").Unrestricted);
    }
}
