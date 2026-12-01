using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Security
{
    public sealed class UserPermission
    {
        public string FunctionCode { get; set; }
        public string ActionCode { get; set; }
        public bool IsAllowed { get; set; }
    }

    public sealed class UserDataScope
    {
        public string ScopeSource { get; set; }
        public string FunctionCode { get; set; }
        public string ScopeType { get; set; }
        public string ScopeValue { get; set; }
        public string SiteCode { get; set; }
        public bool IsAllowed { get; set; }
    }

    /// <summary>Kết quả <see cref="UserSession.ResolveScopeValues"/>: mọi giá trị (Unrestricted) hoặc đúng tập Values.</summary>
    public sealed class ScopeValueSet
    {
        public bool Unrestricted { get; private set; }
        public IReadOnlyCollection<string> Values { get; private set; }
        public ScopeValueSet(bool unrestricted, IEnumerable<string> values)
        {
            Unrestricted = unrestricted;
            Values = (values ?? Enumerable.Empty<string>()).ToList().AsReadOnly();
        }
        public bool Contains(string value)
        {
            return Unrestricted || Values.Contains(value ?? string.Empty, StringComparer.OrdinalIgnoreCase);
        }
    }

    public sealed class UserSession
    {
        private readonly HashSet<string> _permissions;
        public long UserId { get; private set; }
        public string UserName { get; private set; }
        public string DisplayName { get; private set; }
        public string EmployeeCode { get; private set; }
        public string ActorCode => string.IsNullOrWhiteSpace(EmployeeCode) ? UserName : EmployeeCode;
        public bool MustChangePassword { get; private set; }
        public IReadOnlyList<UserPermission> Permissions { get; private set; }
        public IReadOnlyList<UserDataScope> DataScopes { get; private set; }

        public static UserSession Current { get; private set; }

        public UserSession(long userId, string userName, string displayName, string employeeCode,
            bool mustChangePassword, IEnumerable<UserPermission> permissions, IEnumerable<UserDataScope> scopes)
        {
            UserId = userId;
            UserName = userName ?? string.Empty;
            DisplayName = displayName ?? string.Empty;
            EmployeeCode = employeeCode;
            MustChangePassword = mustChangePassword;
            Permissions = (permissions ?? Enumerable.Empty<UserPermission>()).ToList().AsReadOnly();
            DataScopes = (scopes ?? Enumerable.Empty<UserDataScope>()).ToList().AsReadOnly();
            _permissions = new HashSet<string>(Permissions.Where(p => p.IsAllowed)
                .Select(p => Key(p.FunctionCode, p.ActionCode)), StringComparer.OrdinalIgnoreCase);
        }

        public static void SignIn(UserSession session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            Current = session;
        }

        public static void SignOut() { Current = null; }

        public bool HasPermission(string functionCode, string actionCode)
        {
            return _permissions.Contains(Key(functionCode, actionCode));
        }

        public void DemandPermission(string functionCode, string actionCode)
        {
            if (!HasPermission(functionCode, actionCode))
                throw new UnauthorizedAccessException("Tài khoản không có quyền " + actionCode +
                    " tại chức năng " + functionCode + ".");
        }

        /// <summary>Chiều dữ liệu nằm DƯỚI một Site. Cấp quyền SITE cho một Site là cấp mọi chiều này trong Site đó.</summary>
        private static readonly string[] SiteChildScopeTypes = { "AREA", "DEPARTMENT", "WAREHOUSE", "LINE", "PROCESS" };

        /// <summary>
        /// Quy tắc phạm vi dữ liệu DUY NHẤT của toàn hệ thống (mọi chức năng đều đi qua đây):
        /// 1) Một chính sách USER cho chức năng là danh sách cho phép đầy đủ; không có thì dùng scope của role.
        /// 2) DENY Site chặn mọi chiều con của Site đó (AREA, DEPARTMENT, WAREHOUSE, LINE, PROCESS). Dòng khớp trực tiếp: có bất kỳ dòng DENY nào khớp thì từ chối; có dòng ALLOW khớp thì cho phép (ALL khớp mọi loại).
        /// 3) Không có dòng khớp trực tiếp: quyền SITE của Site đó bao trùm mọi chiều con trong Site (DEPARTMENT, WAREHOUSE, LINE, PROCESS)
        ///    — "mỗi Site đều có đủ chức năng, quyền theo Site". Chỉ khi chính sách có danh sách ALLOW riêng của chiều đó tại Site
        ///    (vd. DEPARTMENT=SMT) thì danh sách ấy thu hẹp quyền: giá trị ngoài danh sách bị từ chối.
        /// 4) Không có quyền SITE của Site thì không bao giờ được cascade; thiếu scope luôn là từ chối, không phải ALL.
        /// </summary>
        public bool HasDataScope(string functionCode, string scopeType, string scopeValue, string siteCode)
        {
            var policy = EffectivePolicy(functionCode);
            if (policy.Count == 0) return false;

            // Từ chối Site là từ chối mọi chiều con trong Site đó, kể cả khi có dòng ALL cho phép rộng hơn.
            if (SiteDenied(policy, scopeType, siteCode)) return false;

            var matched = policy.Where(s => ScopeMatches(s, scopeType, scopeValue, siteCode)).ToList();
            if (matched.Any(s => !s.IsAllowed)) return false;
            if (matched.Any(s => s.IsAllowed)) return true;

            return CascadesFromSite(policy, scopeType, siteCode);
        }

        /// <summary>
        /// Giá trị của một chiều con (phòng ban, kho, chuyền...) mà tài khoản được dùng trong một Site:
        /// Unrestricted = mọi giá trị; ngược lại chỉ các giá trị trong Values. Dùng chung quy tắc với <see cref="HasDataScope"/>
        /// để màn hình lọc danh sách và dịch vụ kiểm quyền không bao giờ lệch nhau.
        /// </summary>
        public ScopeValueSet ResolveScopeValues(string functionCode, string scopeType, string siteCode)
        {
            var policy = EffectivePolicy(functionCode);
            var values = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (policy.Count == 0 || SiteDenied(policy, scopeType, siteCode)) return new ScopeValueSet(false, values);

            Func<UserDataScope, bool> inSite = s => string.IsNullOrWhiteSpace(s.SiteCode) ||
                string.Equals(s.SiteCode, siteCode, StringComparison.OrdinalIgnoreCase);
            Func<UserDataScope, bool> isType = s => string.Equals(s.ScopeType, scopeType, StringComparison.OrdinalIgnoreCase);

            // Giá trị bị từ chối rõ ràng luôn thắng, kể cả khi quyền rộng.
            bool wildcardDenied = policy.Any(s => !s.IsAllowed && inSite(s) && isType(s) && s.ScopeValue == "*");
            if (wildcardDenied) return new ScopeValueSet(false, values);

            bool unrestricted =
                policy.Any(s => s.IsAllowed && inSite(s) &&
                    (string.Equals(s.ScopeType, "ALL", StringComparison.OrdinalIgnoreCase) || (isType(s) && s.ScopeValue == "*"))) ||
                CascadesFromSite(policy, scopeType, siteCode);

            foreach (var s in policy.Where(x => x.IsAllowed && inSite(x) && isType(x) &&
                         !string.IsNullOrWhiteSpace(x.ScopeValue) && x.ScopeValue != "*"))
                if (HasDataScope(functionCode, scopeType, s.ScopeValue.Trim(), siteCode)) values.Add(s.ScopeValue.Trim());

            return new ScopeValueSet(unrestricted, values);
        }

        private List<UserDataScope> EffectivePolicy(string functionCode)
        {
            Func<UserDataScope, bool> appliesToFunction = s =>
                string.IsNullOrWhiteSpace(s.FunctionCode) ||
                string.Equals(s.FunctionCode, functionCode, StringComparison.OrdinalIgnoreCase);
            Func<UserDataScope, bool> isUser = s => string.Equals(s.ScopeSource, "USER", StringComparison.OrdinalIgnoreCase);
            // Quyền Site cấp CHO TÀI KHOẢN trên mọi chức năng (FunctionCode rỗng, ScopeType SITE) là phần CỘNG THÊM vào quyền của vai trò
            // (một tài khoản nhiều Site: Site từ vai trò + Site cấp riêng, deny luôn thắng), KHÔNG thay thế chính sách của vai trò.
            Func<UserDataScope, bool> isAccountSiteGrant = s => isUser(s) && string.IsNullOrWhiteSpace(s.FunctionCode) &&
                string.Equals(s.ScopeType, "SITE", StringComparison.OrdinalIgnoreCase);

            // Once a user-specific scope policy exists for this function, it is the complete
            // allow-list. Do not fall back to a broader role scope when no user row matches.
            var userPolicy = DataScopes.Where(s => isUser(s) && appliesToFunction(s) && !isAccountSiteGrant(s)).ToList();
            var basePolicy = userPolicy.Count > 0
                ? userPolicy
                : DataScopes.Where(s => !isUser(s) && appliesToFunction(s)).ToList();
            // Chức năng đã có danh sách cho phép riêng của tài khoản thì danh sách đó vẫn là toàn bộ (ngoại lệ có chủ đích):
            // Site cấp chung không được mở rộng nó, nhưng Site bị deny chung vẫn chặn.
            var siteGrants = DataScopes.Where(s => isAccountSiteGrant(s) && (userPolicy.Count == 0 || !s.IsAllowed)).ToList();
            if (siteGrants.Count > 0) basePolicy.AddRange(siteGrants);
            return basePolicy;
        }

        /// <summary>
        /// Tài khoản có được làm việc tại Site này ở BẤT KỲ chức năng nào mà tài khoản được xem không (chỉ trong bộ nhớ, không gọi DB).
        /// Dùng làm chốt chặn cuối cho Site làm việc của phiên: Site đã chọn từ trước nhưng quyền vừa bị thu hồi thì không được dùng tiếp.
        /// Dịch vụ vẫn phải tự kiểm chức năng + thao tác + Site qua AuthorizationGuard trước khi đụng dữ liệu.
        /// </summary>
        public bool CanWorkInSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) return false;
            string site = siteCode.Trim();
            foreach (string function in Permissions
                .Where(p => p != null && p.IsAllowed && !string.IsNullOrWhiteSpace(p.FunctionCode) &&
                            string.Equals((p.ActionCode ?? string.Empty).Trim(), "VIEW", StringComparison.OrdinalIgnoreCase))
                .Select(p => p.FunctionCode.Trim()).Distinct(StringComparer.OrdinalIgnoreCase))
                if (HasDataScope(function, "SITE", site, site)) return true;
            return false;
        }

        private static bool ScopeMatches(UserDataScope s, string scopeType, string scopeValue, string siteCode)
        {
            return (string.Equals(s.ScopeType, "ALL", StringComparison.OrdinalIgnoreCase) ||
                    (string.Equals(s.ScopeType, scopeType, StringComparison.OrdinalIgnoreCase) &&
                     (s.ScopeValue == "*" || string.Equals(s.ScopeValue, scopeValue, StringComparison.OrdinalIgnoreCase)))) &&
                   (string.IsNullOrWhiteSpace(s.SiteCode) ||
                    string.Equals(s.SiteCode, siteCode, StringComparison.OrdinalIgnoreCase));
        }

        private static bool SiteDenied(List<UserDataScope> policy, string scopeType, string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) return false;
            if (!SiteChildScopeTypes.Contains(scopeType ?? string.Empty, StringComparer.OrdinalIgnoreCase)) return false;
            return policy.Any(s => !s.IsAllowed &&
                string.Equals(s.ScopeType, "SITE", StringComparison.OrdinalIgnoreCase) &&
                ScopeMatches(s, "SITE", siteCode, siteCode));
        }

        private static bool CascadesFromSite(List<UserDataScope> policy, string scopeType, string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) return false;
            if (!SiteChildScopeTypes.Contains(scopeType ?? string.Empty, StringComparer.OrdinalIgnoreCase)) return false;

            var siteRows = policy.Where(s => ScopeMatches(s, "SITE", siteCode, siteCode)).ToList();
            if (siteRows.Count == 0 || siteRows.Any(s => !s.IsAllowed) || !siteRows.Any(s => s.IsAllowed)) return false;

            bool narrowed = policy.Any(s => s.IsAllowed &&
                string.Equals(s.ScopeType, scopeType, StringComparison.OrdinalIgnoreCase) &&
                (string.IsNullOrWhiteSpace(s.SiteCode) || string.Equals(s.SiteCode, siteCode, StringComparison.OrdinalIgnoreCase)));
            return !narrowed;
        }

        private static string Key(string functionCode, string actionCode)
        {
            return (functionCode ?? string.Empty).Trim().ToUpperInvariant() + "|" +
                   (actionCode ?? string.Empty).Trim().ToUpperInvariant();
        }
    }
}