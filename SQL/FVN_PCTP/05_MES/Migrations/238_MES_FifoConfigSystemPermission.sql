/*
 Migration 238: SYSTEM.FIFO_CONFIG becomes a standard system-wide function (menu "Cấu hình hệ thống").
   VIEW = open / read, CREATE = add rules, EDIT = switch EnforceFifo, DELETE = remove rules; every action also needs SITE (or ALL) data scope.
 Before this release writing required VIEW + ADMIN, so existing ADMIN grants (role and per-account) are carried forward to
 CREATE / EDIT / DELETE. Rows that already exist are never changed. No data scope is granted automatically.
 Apply after 237. SQL Server 2016 compatible. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61690, 'Migration 238 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '237')
    THROW 61691, 'Migration 237 must be applied before 238.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'SEC.UserFunctionOverride', N'U') IS NULL
    THROW 61692, 'RBAC objects are missing. Apply security migrations 037+ first.', 1;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '238')
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE SEC.FunctionCatalog
           SET FunctionName = N'Cấu hình bắt buộc FIFO (Site / Area / Location / Mã hàng)', ModuleCode = 'SYSTEM', IsActive = 1
         WHERE FunctionCode = 'SYSTEM.FIFO_CONFIG';
        IF @@ROWCOUNT = 0
            INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, SortOrder)
            VALUES('SYSTEM.FIFO_CONFIG', 'SYSTEM', N'Cấu hình bắt buộc FIFO (Site / Area / Location / Mã hàng)', 930);

        INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
        SELECT r.RoleId, 'SYSTEM.FIFO_CONFIG', a.ActionCode, 1
        FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a
        WHERE r.RoleCode = 'SYSTEM_ADMIN'
          AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
                          WHERE p.RoleId = r.RoleId AND p.FunctionCode = 'SYSTEM.FIFO_CONFIG' AND p.ActionCode = a.ActionCode);

        INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
        SELECT p.RoleId, p.FunctionCode, a.ActionCode, p.IsAllowed
        FROM SEC.RoleFunctionPermission p
        CROSS JOIN (VALUES ('CREATE'), ('EDIT'), ('DELETE')) a(ActionCode)
        WHERE p.FunctionCode = 'SYSTEM.FIFO_CONFIG' AND p.ActionCode = 'ADMIN'
          AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                          WHERE x.RoleId = p.RoleId AND x.FunctionCode = p.FunctionCode AND x.ActionCode = a.ActionCode);

        INSERT SEC.UserFunctionOverride(UserId, FunctionCode, ActionCode, Effect)
        SELECT o.UserId, o.FunctionCode, a.ActionCode, o.Effect
        FROM SEC.UserFunctionOverride o
        CROSS JOIN (VALUES ('CREATE'), ('EDIT'), ('DELETE')) a(ActionCode)
        WHERE o.FunctionCode = 'SYSTEM.FIFO_CONFIG' AND o.ActionCode = 'ADMIN'
          AND NOT EXISTS (SELECT 1 FROM SEC.UserFunctionOverride x
                          WHERE x.UserId = o.UserId AND x.FunctionCode = o.FunctionCode AND x.ActionCode = a.ActionCode);

        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('238', N'FIFO configuration: system-wide menu, per-action permissions');
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
/* Review: effective role grants. */
SELECT r.RoleCode, p.ActionCode, p.IsAllowed
FROM SEC.RoleFunctionPermission p JOIN SEC.Role r ON r.RoleId = p.RoleId
WHERE p.FunctionCode = 'SYSTEM.FIFO_CONFIG' ORDER BY r.RoleCode, p.ActionCode;
/* Roles that may VIEW but have no Site / ALL scope: grant one on the permission screen, otherwise they are refused. */
SELECT r.RoleCode AS RoleMissingSiteScope
FROM SEC.Role r
WHERE EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
              WHERE p.RoleId = r.RoleId AND p.FunctionCode = 'SYSTEM.FIFO_CONFIG' AND p.ActionCode = 'VIEW' AND p.IsAllowed = 1)
  AND NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope s
                  WHERE s.RoleId = r.RoleId AND s.IsAllowed = 1 AND s.ScopeType IN ('ALL', 'SITE')
                    AND (s.FunctionCode IS NULL OR s.FunctionCode = 'SYSTEM.FIFO_CONFIG'));
GO
