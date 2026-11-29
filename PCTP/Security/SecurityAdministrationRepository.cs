using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Security;
using PCTP.Infrastructure.Security;

namespace PCTP.Security
{
    public sealed class SecurityAdministrationRepository
    {
        private readonly string _connectionString;
        public SecurityAdministrationRepository()
        {
            _connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Không tìm thấy connection string FVN_PCTP.");
        }

        private static void Demand(string functionCode, string actionCode)
        {
            AuthorizationGuard.Demand(functionCode, actionCode);
        }

        private DataTable Query(string procedure, Action<SqlParameterCollection> parameters = null)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 60;
                if (parameters != null) parameters(cmd.Parameters);
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        private void Execute(string procedure, Action<SqlParameterCollection> parameters)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 60;
                parameters(cmd.Parameters);
                cn.Open(); cmd.ExecuteNonQuery();
            }
        }

        public DataTable ListUsers() { Demand("ADMIN.USER_MANAGEMENT", "VIEW"); return Query("SEC.usp_Admin_ListUsers"); }
        public DataTable ListRoles() { Demand("ADMIN.ROLE_MANAGEMENT", "VIEW"); return Query("SEC.usp_Admin_ListRoles"); }
        public DataTable ListPermissions(int roleId)
        {
            Demand("ADMIN.ROLE_MANAGEMENT", "VIEW");
            return Query("SEC.usp_Admin_ListFunctionCatalog", p => p.Add("@RoleId", SqlDbType.Int).Value = roleId);
        }
        public DataTable ListRoleScopes(int roleId)
        {
            Demand("ADMIN.ROLE_MANAGEMENT", "VIEW");
            return Query("SEC.usp_Admin_ListRoleDataScopes", p => p.Add("@RoleId", SqlDbType.Int).Value = roleId);
        }
        public DataTable ListUserRoles(long userId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "VIEW");
            return Query("SEC.usp_Admin_ListUserRoles", p => p.Add("@UserId", SqlDbType.BigInt).Value = userId);
        }
        public DataTable ListAudit() { Demand("ADMIN.AUDIT", "VIEW"); return Query("SEC.usp_Admin_ListAudit"); }

        public void CreateUser(string userName, string displayName, string employeeCode, string email, string password, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            PasswordHasher.ValidatePolicy(password);
            var salt = PasswordHasher.CreateSalt();
            var hash = PasswordHasher.Hash(password, salt);
            Query("SEC.usp_Admin_CreateUser", p =>
            {
                p.Add("@UserName", SqlDbType.NVarChar, 80).Value = userName;
                p.Add("@DisplayName", SqlDbType.NVarChar, 160).Value = displayName;
                p.Add("@EmployeeCode", SqlDbType.NVarChar, 50).Value = (object)employeeCode ?? DBNull.Value;
                p.Add("@Email", SqlDbType.NVarChar, 254).Value = (object)email ?? DBNull.Value;
                p.Add("@PasswordSalt", SqlDbType.VarBinary, 32).Value = salt;
                p.Add("@PasswordHash", SqlDbType.VarBinary, 32).Value = hash;
                p.Add("@PasswordIterations", SqlDbType.Int).Value = PasswordHasher.DefaultIterations;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public int CreateRole(string roleCode, string roleName, string description, long actorId)
        {
            Demand("ADMIN.ROLE_MANAGEMENT", "ADMIN");
            var table = Query("SEC.usp_Admin_CreateRole", p =>
            {
                p.Add("@RoleCode", SqlDbType.VarChar, 50).Value = roleCode;
                p.Add("@RoleName", SqlDbType.NVarChar, 120).Value = roleName;
                p.Add("@Description", SqlDbType.NVarChar, 300).Value = (object)description ?? DBNull.Value;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
            return Convert.ToInt32(table.Rows[0]["RoleId"]);
        }

        public void SaveRolePermission(int roleId, string functionCode, string actionCode, bool allowed, long actorId)
        {
            Demand("ADMIN.ROLE_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_SaveRolePermission", p =>
            {
                p.Add("@RoleId", SqlDbType.Int).Value = roleId;
                p.Add("@FunctionCode", SqlDbType.VarChar, 100).Value = functionCode;
                p.Add("@ActionCode", SqlDbType.VarChar, 20).Value = actionCode;
                p.Add("@IsAllowed", SqlDbType.Bit).Value = allowed;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public void AssignUserRole(long userId, int roleId, bool assigned, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_AssignUserRole", p =>
            {
                p.Add("@UserId", SqlDbType.BigInt).Value = userId;
                p.Add("@RoleId", SqlDbType.Int).Value = roleId;
                p.Add("@IsAssigned", SqlDbType.Bit).Value = assigned;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public void SetUserActive(long userId, bool active, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_SetUserActive", p =>
            {
                p.Add("@UserId", SqlDbType.BigInt).Value = userId;
                p.Add("@IsActive", SqlDbType.Bit).Value = active;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public void ResetPassword(long userId, string password, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            PasswordHasher.ValidatePolicy(password);
            var salt = PasswordHasher.CreateSalt();
            var hash = PasswordHasher.Hash(password, salt);
            Execute("SEC.usp_Admin_ResetPassword", p =>
            {
                p.Add("@UserId", SqlDbType.BigInt).Value = userId;
                p.Add("@PasswordSalt", SqlDbType.VarBinary, 32).Value = salt;
                p.Add("@PasswordHash", SqlDbType.VarBinary, 32).Value = hash;
                p.Add("@PasswordIterations", SqlDbType.Int).Value = PasswordHasher.DefaultIterations;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public void SaveRoleScope(int roleId, string functionCode, string scopeType, string scopeValue, string siteCode, bool allowed, long actorId)
        {
            Demand("ADMIN.ROLE_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_SaveRoleDataScope", p =>
            {
                p.Add("@RoleId", SqlDbType.Int).Value = roleId;
                p.Add("@FunctionCode", SqlDbType.VarChar, 100).Value = (object)functionCode ?? DBNull.Value;
                p.Add("@ScopeType", SqlDbType.VarChar, 20).Value = scopeType;
                p.Add("@ScopeValue", SqlDbType.NVarChar, 100).Value = scopeValue;
                p.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (object)siteCode ?? DBNull.Value;
                p.Add("@IsAllowed", SqlDbType.Bit).Value = allowed;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public DataTable ListUserOverrides(long userId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "VIEW");
            return Query("SEC.usp_Admin_ListUserFunctionOverrides",
                p => p.Add("@UserId", SqlDbType.BigInt).Value = userId);
        }

        public DataTable ListUserScopes(long userId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "VIEW");
            return Query("SEC.usp_Admin_ListUserDataScopes",
                p => p.Add("@UserId", SqlDbType.BigInt).Value = userId);
        }

        public void SaveUserOverride(long userId, string functionCode, string actionCode, string effect, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            if (effect != null && effect != "ALLOW" && effect != "DENY")
                throw new ArgumentException("Hiệu lực quyền phải là ALLOW, DENY hoặc để trống để kế thừa.", nameof(effect));
            Execute("SEC.usp_Admin_SaveUserFunctionOverride", p =>
            {
                p.Add("@UserId", SqlDbType.BigInt).Value = userId;
                p.Add("@FunctionCode", SqlDbType.VarChar, 100).Value = functionCode;
                p.Add("@ActionCode", SqlDbType.VarChar, 20).Value = actionCode;
                p.Add("@Effect", SqlDbType.VarChar, 5).Value = (object)effect ?? DBNull.Value;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        public void SaveUserScope(long userId, string functionCode, string scopeType, string scopeValue,
            string siteCode, bool allowed, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_SaveUserDataScope", p =>
            {
                p.Add("@UserId", SqlDbType.BigInt).Value = userId;
                p.Add("@FunctionCode", SqlDbType.VarChar, 100).Value = (object)functionCode ?? DBNull.Value;
                p.Add("@ScopeType", SqlDbType.VarChar, 20).Value = scopeType;
                p.Add("@ScopeValue", SqlDbType.NVarChar, 100).Value = scopeValue;
                p.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (object)siteCode ?? DBNull.Value;
                p.Add("@IsAllowed", SqlDbType.Bit).Value = allowed;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        /// <summary>Site hiệu lực của một vai trò (ROLE) hoặc tài khoản (USER): quyền chung mọi chức năng, nguồn cấp (riêng / vai trò / ALL) và deny. Migration 091.</summary>
        public DataTable ListSiteAccess(string targetType, long targetId)
        {
            Demand(AdminFunction(targetType), "VIEW");
            return Query("SEC.usp_Admin_ListSiteAccess", p =>
            {
                p.Add("@TargetType", SqlDbType.VarChar, 4).Value = targetType;
                p.Add("@TargetId", SqlDbType.BigInt).Value = targetId;
            });
        }

        /// <summary>mode: GRANT (cấp Site cho mọi chức năng), REVOKE (thu hồi; tự ghi deny nếu Site vẫn còn từ ALL / vai trò), INHERIT (bỏ cấu hình riêng, kế thừa).</summary>
        public void SetSiteAccess(string targetType, long targetId, string siteCode, string mode, long actorId)
        {
            Demand(AdminFunction(targetType), "ADMIN");
            if (mode != "GRANT" && mode != "REVOKE" && mode != "INHERIT")
                throw new ArgumentException("Chế độ phải là GRANT, REVOKE hoặc INHERIT.", nameof(mode));
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("Chưa chọn Site.", nameof(siteCode));
            Execute("SEC.usp_Admin_SetSiteAccess", p =>
            {
                p.Add("@TargetType", SqlDbType.VarChar, 4).Value = targetType;
                p.Add("@TargetId", SqlDbType.BigInt).Value = targetId;
                p.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode.Trim();
                p.Add("@Mode", SqlDbType.VarChar, 7).Value = mode;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }

        private static string AdminFunction(string targetType)
        {
            if (targetType == "ROLE") return "ADMIN.ROLE_MANAGEMENT";
            if (targetType == "USER") return "ADMIN.USER_MANAGEMENT";
            throw new ArgumentException("Đối tượng phải là ROLE hoặc USER.", nameof(targetType));
        }

        public void DeleteUserScope(long scopeId, long actorId)
        {
            Demand("ADMIN.USER_MANAGEMENT", "ADMIN");
            Execute("SEC.usp_Admin_DeleteUserDataScope", p =>
            {
                p.Add("@UserDataScopeId", SqlDbType.BigInt).Value = scopeId;
                p.Add("@ActorUserId", SqlDbType.BigInt).Value = actorId;
            });
        }
    }
}
