using System.Linq;
using PCTP.Security;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Một tài khoản nhiều Site: Site cấp RIÊNG cho tài khoản trên mọi chức năng (FunctionCode rỗng, SITE) CỘNG THÊM vào Site của vai trò,
/// deny luôn thắng; danh sách riêng của tài khoản cho MỘT chức năng vẫn là toàn bộ danh sách của chức năng đó.
/// </summary>
public sealed class UserSessionAccountSiteGrantTests
{
    private const string Shipping = "SHIPPING.DISPATCH";
    private const string Stock = "WAREHOUSE.STOCK_VIEW";

    private static UserDataScope Sc(string type, string value, string source, string function = null, bool allowed = true, string site = null) =>
        new UserDataScope { ScopeSource = source, FunctionCode = function, ScopeType = type, ScopeValue = value, SiteCode = site, IsAllowed = allowed };

    private static UserSession S(params UserDataScope[] scopes) =>
        new UserSession(1, "u", "U", "E1", false,
            new[]
            {
                new UserPermission { FunctionCode = Shipping, ActionCode = "VIEW", IsAllowed = true },
                new UserPermission { FunctionCode = Stock, ActionCode = "VIEW", IsAllowed = true }
            }, scopes);

    [Fact]
    public void Direct_site_is_added_to_the_role_sites_for_every_function()
    {
        var s = S(Sc("SITE", "HVN", "ROLE"), Sc("SITE", "FVN", "USER"));
        foreach (string f in new[] { Shipping, Stock })
        {
            Assert.True(s.HasDataScope(f, "SITE", "HVN", "HVN"));
            Assert.True(s.HasDataScope(f, "SITE", "FVN", "FVN"));
            Assert.False(s.HasDataScope(f, "SITE", "YMVN", "YMVN"));
        }
        Assert.True(s.CanWorkInSite("HVN"));
        Assert.True(s.CanWorkInSite("FVN"));
        Assert.False(s.CanWorkInSite("YMVN"));
    }

    [Fact]
    public void Direct_site_row_does_not_discard_role_warehouse_narrowing()
    {
        var s = S(Sc("SITE", "HVN", "ROLE"), Sc("WAREHOUSE", "W1", "ROLE", site: "HVN"), Sc("SITE", "FVN", "USER"));
        Assert.True(s.HasDataScope(Stock, "WAREHOUSE", "W1", "HVN"));
        Assert.False(s.HasDataScope(Stock, "WAREHOUSE", "W2", "HVN"));   // vai trò vẫn thu hẹp kho ở HVN
        Assert.True(s.HasDataScope(Stock, "WAREHOUSE", "W2", "FVN"));    // Site cấp riêng FVN: mọi kho trong FVN
    }

    [Fact]
    public void Account_deny_beats_role_allow_and_all_scope()
    {
        var s = S(Sc("ALL", "*", "ROLE"), Sc("SITE", "HVN", "USER", allowed: false));
        Assert.False(s.HasDataScope(Shipping, "SITE", "HVN", "HVN"));
        Assert.False(s.HasDataScope(Shipping, "WAREHOUSE", "W", "HVN"));
        Assert.True(s.HasDataScope(Shipping, "SITE", "FVN", "FVN"));
        Assert.False(s.CanWorkInSite("HVN"));
        Assert.True(s.CanWorkInSite("FVN"));
    }

    [Fact]
    public void Function_specific_account_policy_is_still_the_complete_allow_list_for_that_function()
    {
        var s = S(Sc("SITE", "HVN", "ROLE"), Sc("SITE", "FVN", "USER", function: Shipping), Sc("SITE", "YMVN", "USER"));
        Assert.True(s.HasDataScope(Shipping, "SITE", "FVN", "FVN"));
        Assert.False(s.HasDataScope(Shipping, "SITE", "HVN", "HVN"));    // danh sách riêng của Shipping thay vai trò
        Assert.False(s.HasDataScope(Shipping, "SITE", "YMVN", "YMVN"));  // Site cấp chung không mở rộng danh sách riêng
        Assert.True(s.HasDataScope(Stock, "SITE", "HVN", "HVN"));        // chức năng khác không bị ảnh hưởng
        Assert.True(s.HasDataScope(Stock, "SITE", "YMVN", "YMVN"));
    }

    [Fact]
    public void Account_deny_applies_even_inside_a_function_specific_allow_list()
    {
        var s = S(Sc("SITE", "FVN", "USER", function: Shipping), Sc("SITE", "FVN", "USER", allowed: false));
        Assert.False(s.HasDataScope(Shipping, "SITE", "FVN", "FVN"));
    }

    [Fact]
    public void CanWorkInSite_needs_a_VIEW_function_and_ignores_blank_sites()
    {
        var noView = new UserSession(1, "u", "U", "E1", false,
            new[] { new UserPermission { FunctionCode = Shipping, ActionCode = "CREATE", IsAllowed = true } },
            new[] { Sc("SITE", "FVN", "ROLE") });
        Assert.False(noView.CanWorkInSite("FVN"));
        Assert.False(S(Sc("ALL", "*", "ROLE")).CanWorkInSite(" "));
        Assert.True(S(Sc("ALL", "*", "ROLE")).CanWorkInSite("anything"));
    }

    [Fact]
    public void ResolveScopeValues_agrees_with_HasDataScope_for_additive_site_grants()
    {
        var s = S(Sc("SITE", "HVN", "ROLE"), Sc("SITE", "FVN", "USER"));
        Assert.True(s.ResolveScopeValues(Stock, "WAREHOUSE", "FVN").Unrestricted);
        Assert.True(s.ResolveScopeValues(Stock, "WAREHOUSE", "HVN").Unrestricted);
        Assert.False(s.ResolveScopeValues(Stock, "WAREHOUSE", "YMVN").Unrestricted);
        Assert.Empty(s.ResolveScopeValues(Stock, "WAREHOUSE", "YMVN").Values.ToArray());
    }
}
