/*
 Migration 263: split the "Đơn hàng khách hàng" menu into 3 permission codes.
  - SHIPPING.ORDER_UPLOAD          : Mục 1 - Upload đơn hàng khách hàng
  - SHIPPING.ORDER_MANAGE          : Mục 2 - Quản lý đơn hàng đã upload
  - SHIPPING.ORDER_UPLOAD_HISTORY  : Mục 3 - Lịch sử upload / kết quả kiểm tra (chỉ xem)

 Why a new file: 08_Security/089_MES_CustomerOrderUploadPermission.sql uses MigrationVersion '089', the same
 version already registered by 05_MES/Migrations/089_IFS_CustomerSyncAndCustomerMap.sql. If the IFS script ran
 first, the permission script returns early and SHIPPING.ORDER_UPLOAD is never created. This migration therefore
 (re)creates SHIPPING.ORDER_UPLOAD idempotently and does NOT edit 089. Version 263 follows 262 (customer-order import fix); apply after 262.

 Existing grants are preserved: roles that already hold ORDER_UPLOAD get the same actions on ORDER_MANAGE and
 VIEW on ORDER_UPLOAD_HISTORY, so nobody loses access on deploy. Tighten later in the permission matrix.
 Per-account overrides (migration 038) are NOT copied; review them manually if used for ORDER_UPLOAD.
 SQL Server 2016 compatible. Not executed on SQL Server by the author.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 58910, 'Migration 263 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
   OR OBJECT_ID(N'SEC.ActionCatalog', N'U') IS NULL
   OR OBJECT_ID(N'SEC.Role', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58911, 'RBAC objects and MES migration registry must exist before migration 263.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '263') RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Function catalog: three independent codes (upsert). */
    DECLARE @f TABLE(FunctionCode varchar(100) PRIMARY KEY, FunctionName nvarchar(200), SortOrder int);
    INSERT @f VALUES
        ('SHIPPING.ORDER_UPLOAD',         N'Upload đơn hàng khách hàng',                    118),
        ('SHIPPING.ORDER_MANAGE',         N'Quản lý đơn hàng khách hàng đã upload',         119),
        ('SHIPPING.ORDER_UPLOAD_HISTORY', N'Lịch sử upload / kết quả kiểm tra đơn hàng',    120);

    UPDATE c SET ModuleCode='SHIPPING', FunctionName=f.FunctionName, ParentFunctionCode='SHIPPING.DISPATCH',
                 SortOrder=f.SortOrder, IsActive=1
    FROM SEC.FunctionCatalog c JOIN @f f ON f.FunctionCode=c.FunctionCode;

    INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
    SELECT f.FunctionCode, 'SHIPPING', f.FunctionName, 'SHIPPING.DISPATCH', f.SortOrder, 1
    FROM @f f
    WHERE NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

    /* 2. SYSTEM_ADMIN gets every action on all three (also repairs a skipped 089). */
    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, f.FunctionCode, a.ActionCode, 1
    FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @f f
    WHERE r.RoleCode='SYSTEM_ADMIN'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
                      WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);

    /* 3. Keep current access: copy ORDER_UPLOAD grants to ORDER_MANAGE (same actions) and
          to ORDER_UPLOAD_HISTORY (VIEW only). */
    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, 'SHIPPING.ORDER_MANAGE', p.ActionCode, p.IsAllowed
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode='SHIPPING.ORDER_UPLOAD' AND p.IsAllowed=1
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                      WHERE x.RoleId=p.RoleId AND x.FunctionCode='SHIPPING.ORDER_MANAGE' AND x.ActionCode=p.ActionCode);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, 'SHIPPING.ORDER_UPLOAD_HISTORY', p.ActionCode, p.IsAllowed
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode='SHIPPING.ORDER_UPLOAD' AND p.IsAllowed=1 AND p.ActionCode='VIEW'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                      WHERE x.RoleId=p.RoleId AND x.FunctionCode='SHIPPING.ORDER_UPLOAD_HISTORY' AND x.ActionCode=p.ActionCode);

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('263', N'Customer order menu: 3 separate permission codes, repair 089 version collision');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT FunctionCode, FunctionName FROM SEC.FunctionCatalog
WHERE FunctionCode IN ('SHIPPING.ORDER_UPLOAD','SHIPPING.ORDER_MANAGE','SHIPPING.ORDER_UPLOAD_HISTORY')
ORDER BY SortOrder;
GO