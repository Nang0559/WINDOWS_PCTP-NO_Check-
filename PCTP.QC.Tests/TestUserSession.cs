using System.Linq;
using PCTP.Security;
using Xunit;

namespace PCTP.QC.Tests
{
    // UserSession.Current là static toàn cục: các lớp test dùng phiên phải chạy tuần tự.
    [CollectionDefinition("UserSession", DisableParallelization = true)]
    public sealed class UserSessionCollection { }

    internal static class TestUserSession
    {
        public static void SignIn(string siteCode, string actor = "tester", params (string Function, string Action)[] extra)
        {
            string[] functions = { "SHIPPING.DISPATCH", "WAREHOUSE.RECEIPT", "WAREHOUSE.STOCK_VIEW",
                "WAREHOUSE.MOVE", "WAREHOUSE.STOCK_ADJUST", "QUALITY.RETURN" };
            var permissions = functions.SelectMany(f => new[] { "VIEW", "CONFIRM", "CANCEL" }
                .Select(a => new UserPermission { FunctionCode = f, ActionCode = a, IsAllowed = true }))
                .Concat(extra.Select(e => new UserPermission { FunctionCode = e.Function, ActionCode = e.Action, IsAllowed = true }));
            var scopes = functions.Select(f => new UserDataScope { FunctionCode = f, ScopeType = "SITE",
                ScopeValue = siteCode, SiteCode = siteCode, IsAllowed = true });
            UserSession.SignIn(new UserSession(1, actor, "Tester", actor, false, permissions, scopes));
        }
    }
}
