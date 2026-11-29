/*
 Migration 087: dedicated read-only function permission for the finished-goods (FG) shipping screens
   - "Quản lý luồng dữ liệu kho TP"
   - "MES CONTROL TOWER - Dòng chảy kho thành phẩm"

 Why a new function: people who only monitor the FG warehouse must not need SHIPPING.DISPATCH (which also
 allows CONFIRM / CANCEL of deliveries). SHIPPING.FG_TOWER is VIEW-only for monitoring. Write buttons on the
 screens still call the existing delivery operations and are therefore still guarded by SHIPPING.DISPATCH.

 Carry-forward (same convention as 074): every role / user that already holds SHIPPING.DISPATCH VIEW keeps
 seeing the screens, including its Site scopes, so nobody loses access on deploy. Admins can then tune
 SHIPPING.FG_TOWER independently.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 54700, 'Migration 087 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 54701, 'RBAC objects or MES migration registry are missing. Apply security migrations 037+ first.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '087')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'SHIPPING.FG_TOWER')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('SHIPPING.FG_TOWER', 'SHIPPING', N'Theo dõi giao hàng kho thành phẩm (chỉ xem)', 'SHIPPING.DISPATCH', 125, 1);
    ELSE
        UPDATE SEC.FunctionCatalog
           SET ModuleCode = 'SHIPPING',
               FunctionName = N'Theo dõi giao hàng kho thành phẩm (chỉ xem)',
               ParentFunctionCode = 'SHIPPING.DISPATCH',
               IsActive = 1
         WHERE FunctionCode = 'SHIPPING.FG_TOWER';

    /* SYSTEM_ADMIN: explicit grants for the new function. */
    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, 'SHIPPING.FG_TOWER', a.ActionCode, 1
    FROM SEC.Role r
    CROSS JOIN SEC.ActionCatalog a
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleFunctionPermission p
          WHERE p.RoleId = r.RoleId AND p.FunctionCode = 'SHIPPING.FG_TOWER' AND p.ActionCode = a.ActionCode
      );

    /* Carry forward only VIEW (the tower is read-only). */
    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, 'SHIPPING.FG_TOWER', p.ActionCode, p.IsAllowed
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode = 'SHIPPING.DISPATCH'
      AND p.ActionCode = 'VIEW'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleFunctionPermission x
          WHERE x.RoleId = p.RoleId AND x.FunctionCode = 'SHIPPING.FG_TOWER' AND x.ActionCode = p.ActionCode
      );

    /* Preserve existing role Site scopes. */
    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.RoleId, 'SHIPPING.FG_TOWER', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.RoleDataScope s
    WHERE s.FunctionCode = 'SHIPPING.DISPATCH'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleDataScope x
          WHERE x.RoleId = s.RoleId
            AND x.FunctionCode = 'SHIPPING.FG_TOWER'
            AND x.ScopeType = s.ScopeType
            AND x.ScopeValue = s.ScopeValue
            AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N'')
      );

    /* Preserve explicit user Site scopes. */
    INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.UserId, 'SHIPPING.FG_TOWER', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.UserDataScope s
    WHERE s.FunctionCode = 'SHIPPING.DISPATCH'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.UserDataScope x
          WHERE x.UserId = s.UserId
            AND x.FunctionCode = 'SHIPPING.FG_TOWER'
            AND x.ScopeType = s.ScopeType
            AND x.ScopeValue = s.ScopeValue
            AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N'')
      );

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('087', N'FG shipping tower view-only function permission SHIPPING.FG_TOWER');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT FunctionCode, FunctionName
FROM SEC.FunctionCatalog
WHERE FunctionCode = 'SHIPPING.FG_TOWER';
GO
