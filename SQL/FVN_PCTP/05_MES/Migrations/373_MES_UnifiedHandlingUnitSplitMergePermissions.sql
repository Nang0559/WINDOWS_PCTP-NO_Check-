/*
 373: separate HU lifecycle permissions for Finished Goods and Components.
 Uses the existing SEC RBAC model. No operational role is granted automatically.
 SYSTEM_ADMIN receives explicit action grants and active-Site scopes.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59100, N'Migration 373 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.ActionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleDataScope', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59101, N'Missing RBAC or migration registry objects; apply security foundation first.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '373') RETURN;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '372')
    THROW 59102, N'Migration 372 must be completed before migration 373.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'HU.FG')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('HU.FG', 'WAREHOUSE', N'Quản lý vòng đời HU thành phẩm', NULL, 410, 1);
    ELSE
        UPDATE SEC.FunctionCatalog SET ModuleCode='WAREHOUSE', FunctionName=N'Quản lý vòng đời HU thành phẩm', IsActive=1
        WHERE FunctionCode='HU.FG';

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'HU.COMPONENT')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('HU.COMPONENT', 'WAREHOUSE', N'Quản lý vòng đời HU linh kiện', NULL, 420, 1);
    ELSE
        UPDATE SEC.FunctionCatalog SET ModuleCode='WAREHOUSE', FunctionName=N'Quản lý vòng đời HU linh kiện', IsActive=1
        WHERE FunctionCode='HU.COMPONENT';

    /* Read/post/cancel/print are scoped by HU kind; split and merge creation are independently assignable. */
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='HU.FG.SPLIT')
        INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,SortOrder,IsActive)
        VALUES('HU.FG.SPLIT','WAREHOUSE',N'Tách HU thành phẩm',411,1);
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='HU.FG.MERGE')
        INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,SortOrder,IsActive)
        VALUES('HU.FG.MERGE','WAREHOUSE',N'Ghép HU thành phẩm',412,1);
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='HU.COMPONENT.SPLIT')
        INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,SortOrder,IsActive)
        VALUES('HU.COMPONENT.SPLIT','WAREHOUSE',N'Tách HU linh kiện',421,1);
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='HU.COMPONENT.MERGE')
        INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,SortOrder,IsActive)
        VALUES('HU.COMPONENT.MERGE','WAREHOUSE',N'Ghép HU linh kiện',422,1);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, x.FunctionCode, x.ActionCode, 1
    FROM SEC.Role r
    CROSS JOIN (VALUES
        ('HU.FG','VIEW'),('HU.FG','CONFIRM'),('HU.FG','CANCEL'),('HU.FG','PRINT'),
        ('HU.COMPONENT','VIEW'),('HU.COMPONENT','CONFIRM'),('HU.COMPONENT','CANCEL'),('HU.COMPONENT','PRINT'),
        ('HU.FG.SPLIT','VIEW'),('HU.FG.SPLIT','CREATE'),('HU.FG.MERGE','VIEW'),('HU.FG.MERGE','CREATE'),
        ('HU.COMPONENT.SPLIT','VIEW'),('HU.COMPONENT.SPLIT','CREATE'),('HU.COMPONENT.MERGE','VIEW'),('HU.COMPONENT.MERGE','CREATE')
    ) x(FunctionCode,ActionCode)
    WHERE r.RoleCode='SYSTEM_ADMIN'
      AND EXISTS (SELECT 1 FROM SEC.ActionCatalog ac WHERE ac.ActionCode=x.ActionCode)
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
          WHERE p.RoleId=r.RoleId AND p.FunctionCode=x.FunctionCode AND p.ActionCode=x.ActionCode);

    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT r.RoleId, f.FunctionCode, 'SITE', s.SiteCode, s.SiteCode, 1
    FROM SEC.Role r
    CROSS JOIN (VALUES ('HU.FG'),('HU.FG.SPLIT'),('HU.FG.MERGE'),
                       ('HU.COMPONENT'),('HU.COMPONENT.SPLIT'),('HU.COMPONENT.MERGE')) f(FunctionCode)
    CROSS JOIN dbo.FVN_PCTPSite s
    WHERE r.RoleCode='SYSTEM_ADMIN' AND s.IsActive=1
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope x
          WHERE x.RoleId=r.RoleId AND x.FunctionCode=f.FunctionCode
            AND x.ScopeType='SITE' AND x.ScopeValue=s.SiteCode
            AND ISNULL(x.SiteCode,N'')=s.SiteCode);

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('373', N'Unified HU FG and Component split/merge RBAC permissions');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT FunctionCode, FunctionName, IsActive
FROM SEC.FunctionCatalog
WHERE FunctionCode IN ('HU.FG','HU.FG.SPLIT','HU.FG.MERGE','HU.COMPONENT','HU.COMPONENT.SPLIT','HU.COMPONENT.MERGE')
ORDER BY FunctionCode;
GO
