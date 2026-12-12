/*
 089: separate customer-order upload from delivery dispatch.
 SQL Server 2016 compatible. Grants the new function only to SYSTEM_ADMIN;
 operational roles/users must be assigned explicitly in the permission matrix.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 58900, 'Migration 089 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'SEC.ActionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58901, 'RBAC objects and MES migration registry must exist before migration 089.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089') RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'SHIPPING.ORDER_UPLOAD')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('SHIPPING.ORDER_UPLOAD', 'SHIPPING', N'Upload và quản lý đơn hàng khách hàng', 'SHIPPING.DISPATCH', 118, 1);
    ELSE
        UPDATE SEC.FunctionCatalog
           SET ModuleCode = 'SHIPPING',
               FunctionName = N'Upload và quản lý đơn hàng khách hàng',
               ParentFunctionCode = 'SHIPPING.DISPATCH',
               IsActive = 1
         WHERE FunctionCode = 'SHIPPING.ORDER_UPLOAD';

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, 'SHIPPING.ORDER_UPLOAD', a.ActionCode, 1
    FROM SEC.Role r
    CROSS JOIN SEC.ActionCatalog a
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND NOT EXISTS
      (
          SELECT 1 FROM SEC.RoleFunctionPermission p
          WHERE p.RoleId = r.RoleId
            AND p.FunctionCode = 'SHIPPING.ORDER_UPLOAD'
            AND p.ActionCode = a.ActionCode
      );

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('089', N'Separate customer order upload module and RBAC function');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT FunctionCode, FunctionName
FROM SEC.FunctionCatalog
WHERE FunctionCode = 'SHIPPING.ORDER_UPLOAD';
GO
