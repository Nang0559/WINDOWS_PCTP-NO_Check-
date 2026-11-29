using System;
using System.Collections.Generic;
using System.Linq;
using PCTP.Framework.Documents;
using PCTP.Security;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Site làm việc của một phiên không gắn với một màn hình. Trước đây shell chỉ xét WAREHOUSE.STOCK_VIEW nên tài khoản chỉ
/// được cấp Site ở Giao hàng / MES bị coi là chưa có Site nào. <see cref="DocumentSiteResolver.CandidatesAcrossFunctions"/>
/// lấy hợp Site của mọi chức năng tài khoản được xem; các test này ghim hành vi đó (kể cả deny và scope theo chức năng).
/// </summary>
public sealed class SitePermissionAcrossFunctionsTests
{
    private const string Stock = "WAREHOUSE.STOCK_VIEW";
    private const string Shipping = "SHIPPING.DISPATCH";
    private const string Production = "MES.PRODUCTION_EXECUTION";

    private static UserSession Session(UserPermission[] permissions, params UserDataScope[] scopes) =>
        new UserSession(1, "u", "User", "E1", false, permissions, scopes);

    private static UserPermission Perm(string function, string action = "VIEW", bool allowed = true) =>
        new UserPermission { FunctionCode = function, ActionCode = action, IsAllowed = allowed };

    private static UserDataScope Scope(string type, string value, string site = null, string function = null,
        bool allowed = true, string source = "ROLE") =>
        new UserDataScope { ScopeSource = source, FunctionCode = function, ScopeType = type, ScopeValue = value, SiteCode = site, IsAllowed = allowed };

    private static IEnumerable<string> Sites() => new[] { "HVN", "FVN" };

    [Fact]
    public void Account_granted_only_shipping_at_one_site_gets_that_site_not_nothing()
    {
        var session = Session(new[] { Perm(Shipping) }, Scope("SITE", "FVN", function: Shipping));

        // Hành vi cũ (chức năng đại diện) -> rỗng: đây chính là lỗi.
        Assert.Empty(DocumentSiteResolver.Candidates(session, Stock, Sites));
        Assert.Equal("FVN", Assert.Single(DocumentSiteResolver.CandidatesAcrossFunctions(session, Sites)));
    }

    [Fact]
    public void Sites_of_different_functions_are_united()
    {
        var session = Session(new[] { Perm(Stock), Perm(Shipping) },
            Scope("SITE", "HVN", function: Stock), Scope("SITE", "FVN", function: Shipping));

        Assert.Equal(new[] { "FVN", "HVN" }, DocumentSiteResolver.CandidatesAcrossFunctions(session, Sites).ToArray());
    }

    [Fact]
    public void A_scope_without_VIEW_permission_on_that_function_grants_no_site()
    {
        // AuthorizationGuard.Demand luôn đòi VIEW trước mọi hành động khác, nên chỉ có CREATE là không dùng được.
        var onlyCreate = Session(new[] { Perm(Production, "CREATE") }, Scope("SITE", "HVN", function: Production));
        Assert.Empty(DocumentSiteResolver.CandidatesAcrossFunctions(onlyCreate, Sites));

        var viewDenied = Session(new[] { Perm(Production, allowed: false) }, Scope("SITE", "HVN", function: Production));
        Assert.Empty(DocumentSiteResolver.CandidatesAcrossFunctions(viewDenied, Sites));
    }

    [Fact]
    public void An_explicit_deny_still_removes_the_site_from_the_union()
    {
        var session = Session(new[] { Perm(Shipping) }, Scope("ALL", "*"), Scope("SITE", "HVN", allowed: false));
        Assert.Equal("FVN", Assert.Single(DocumentSiteResolver.CandidatesAcrossFunctions(session, Sites)));
    }

    [Fact]
    public void A_user_policy_for_a_function_stays_the_complete_allow_list_for_that_function()
    {
        var session = Session(new[] { Perm(Shipping) },
            Scope("ALL", "*"), Scope("SITE", "FVN", function: Shipping, source: "USER"));
        Assert.Equal("FVN", Assert.Single(DocumentSiteResolver.CandidatesAcrossFunctions(session, Sites)));
    }

    [Fact]
    public void Active_sites_are_loaded_once_however_many_functions_span_every_site()
    {
        int calls = 0;
        var session = Session(new[] { Perm(Stock), Perm(Shipping), Perm(Production) }, Scope("ALL", "*"));

        var sites = DocumentSiteResolver.CandidatesAcrossFunctions(session, () => { calls++; return Sites(); });

        Assert.Equal(new[] { "FVN", "HVN" }, sites.ToArray());
        Assert.Equal(1, calls);
    }

    [Fact]
    public void Account_without_any_permission_or_scope_gets_no_site_and_never_loads_sites()
    {
        int calls = 0;
        Assert.Empty(DocumentSiteResolver.CandidatesAcrossFunctions(Session(new UserPermission[0]), () => { calls++; return Sites(); }));
        Assert.Equal(0, calls);
    }

    [Fact]
    public void Null_loader_with_an_ALL_scope_does_not_throw_and_names_no_site()
    {
        var session = Session(new[] { Perm(Shipping) }, Scope("ALL", "*"));
        Assert.Empty(DocumentSiteResolver.CandidatesAcrossFunctions(session, null));
    }

    [Fact]
    public void Null_session_is_rejected()
    {
        Assert.Throws<ArgumentNullException>(() => DocumentSiteResolver.CandidatesAcrossFunctions(null, Sites));
    }
}
