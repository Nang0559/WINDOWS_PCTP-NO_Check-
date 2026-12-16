using PCTP.Infrastructure.Security;
using PCTP.Security;
using System;
using System.Linq;

namespace PCTP.AI
{
    /// <summary>Fail-closed authorization for AI queries that scan a complete Site.</summary>
    internal static class PctpAiScope
    {
        public static void DemandSite(string function, string site)
        {
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Chưa xác định Site làm việc.");
            AuthorizationGuard.DemandScope(function, "SITE", site, site);
        }

        /// <summary>
        /// AI reports currently aggregate the whole Site. Until SQL applies row-level predicates
        /// for child dimensions, reject accounts with any explicit child-dimension allow/deny rule.
        /// This deliberately prefers a safe refusal over exposing rows outside a user's scope.
        /// </summary>
        public static void DemandWholeSite(string function, string site)
        {
            DemandSite(function, site);
            var session = UserSession.Current;
            var applicable = session.DataScopes.Where(s => s != null &&
                (string.IsNullOrWhiteSpace(s.FunctionCode) ||
                 string.Equals(s.FunctionCode, function, StringComparison.OrdinalIgnoreCase)) &&
                (string.IsNullOrWhiteSpace(s.SiteCode) ||
                 string.Equals(s.SiteCode, site, StringComparison.OrdinalIgnoreCase))).ToList();

            foreach (string type in new[] { "AREA", "DEPARTMENT", "WAREHOUSE", "LINE", "PROCESS" })
            {
                bool hasExplicitChildRule = applicable.Any(s =>
                    string.Equals(s.ScopeType, type, StringComparison.OrdinalIgnoreCase) &&
                    !string.IsNullOrWhiteSpace(s.ScopeValue) && s.ScopeValue.Trim() != "*");
                bool deniesAll = applicable.Any(s => !s.IsAllowed &&
                    string.Equals(s.ScopeType, "ALL", StringComparison.OrdinalIgnoreCase));
                if (hasExplicitChildRule || deniesAll ||
                    !session.ResolveScopeValues(function, type, site).Unrestricted)
                    throw new UnauthorizedAccessException(
                        "AI hiện chỉ đọc báo cáo toàn Site. Tài khoản đang bị giới hạn phạm vi " +
                        type + "; chưa thể chạy báo cáo tổng hợp này.");
            }
        }
    }
}
