/*
 090: dedicated RBAC function for PCTP-owned Manual Part / BOM authoring.
 Only SYSTEM_ADMIN receives an initial grant. Operational roles must be assigned
 explicitly in the permission matrix and receive explicit Site scopes.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58910, 'Migration 090 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'SEC.ActionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleDataScope', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58911, 'RBAC objects and MES migration registry must exist before migration 090.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '090')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.MANUAL_BOM')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('MES.MANUAL_BOM', 'MES', N'Quản lý Part và BOM nội bộ (MANUAL)', 'MES.BOM_VIEW', 66, 1);
    ELSE
        UPDATE SEC.FunctionCatalog
           SET ModuleCode = 'MES',
               FunctionName = N'Quản lý Part và BOM nội bộ (MANUAL)',
               ParentFunctionCode = 'MES.BOM_VIEW',
               IsActive = 1
         WHERE FunctionCode = 'MES.MANUAL_BOM';

    /* SYSTEM_ADMIN: explicit grants for all actions in the current action catalog. */
    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, 'MES.MANUAL_BOM', a.ActionCode, 1
    FROM SEC.Role r
    CROSS JOIN SEC.ActionCatalog a
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleFunctionPermission p
          WHERE p.RoleId = r.RoleId
            AND p.FunctionCode = 'MES.MANUAL_BOM'
            AND p.ActionCode = a.ActionCode
      );

    /* System administrators can manage internal Part/BOM at active PCTP Sites. */
    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT r.RoleId, 'MES.MANUAL_BOM', 'SITE', s.SiteCode, s.SiteCode, 1
    FROM SEC.Role r
    CROSS JOIN dbo.FVN_PCTPSite s
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND s.IsActive = 1
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleDataScope x
          WHERE x.RoleId = r.RoleId
            AND x.FunctionCode = 'MES.MANUAL_BOM'
            AND x.ScopeType = 'SITE'
            AND x.ScopeValue = s.SiteCode
            AND ISNULL(x.SiteCode, N'') = s.SiteCode
      );

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('090', N'MES Manual Part and BOM dedicated RBAC function');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT FunctionCode, FunctionName
FROM SEC.FunctionCatalog
WHERE FunctionCode = 'MES.MANUAL_BOM';
GO
