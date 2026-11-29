using System;
using System.Collections.Generic;
using System.Linq;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Framework.Documents
{
    /// <summary>Delegates to the existing AuthorizationGuard (RBAC action + SITE data scope). No parallel permission engine.</summary>
    public sealed class SessionDocumentAuthorizer : IDocumentAuthorizer
    {
        public string ActorCode { get { return AuthorizationGuard.ActorCode; } }

        public void DemandView(DocumentFormDefinition document, string siteCode)
        {
            if (document == null) throw new ArgumentNullException("document");
            try
            {
                AuthorizationGuard.DemandScope(document.ViewFunctionCode, "SITE", siteCode, siteCode);
            }
            catch (UnauthorizedAccessException)
            {
                // A user limited to departments has no SITE scope; accept only when the document is
                // department-scoped and at least one DEPARTMENT grant applies at this site.
                if (document.DepartmentField == null) throw;
                AuthorizationGuard.Demand(document.ViewFunctionCode, "VIEW");
                if (GetDataScope(document, siteCode).Departments.Count == 0) throw;
            }
        }

        public DocumentDataScope GetDataScope(DocumentFormDefinition document, string siteCode)
        {
            if (document == null) throw new ArgumentNullException("document");
            if (document.DepartmentField == null) return DocumentDataScope.AllDepartments;

            var session = UserSession.Current;
            if (session == null) throw new UnauthorizedAccessException("Phiên đăng nhập không tồn tại.");
            // Cùng MỘT quy tắc với HasDataScope (UserSession.ResolveScopeValues): quyền SITE bao trùm mọi phòng ban của Site,
            // trừ khi tài khoản có danh sách DEPARTMENT riêng tại Site đó thì danh sách ấy thu hẹp phạm vi.
            var resolved = session.ResolveScopeValues(document.ViewFunctionCode, "DEPARTMENT", siteCode);
            if (resolved.Unrestricted) return DocumentDataScope.AllDepartments;
            return new DocumentDataScope(false, new HashSet<string>(resolved.Values, StringComparer.OrdinalIgnoreCase));
        }

        public void DemandCommand(DocumentFormDefinition document, DocumentCommandDefinition command, string siteCode)
        {
            if (document == null) throw new ArgumentNullException("document");
            if (command == null) throw new ArgumentNullException("command");
            AuthorizationGuard.DemandActionAndScope(command.PermissionCode, command.ActionCode, "SITE", siteCode, siteCode);
        }

        public bool IsCommandAllowed(DocumentFormDefinition document, DocumentCommandDefinition command, string siteCode)
        {
            try
            {
                DemandCommand(document, command, siteCode);
                return true;
            }
            catch (UnauthorizedAccessException)
            {
                return false;
            }
        }
    }
}
