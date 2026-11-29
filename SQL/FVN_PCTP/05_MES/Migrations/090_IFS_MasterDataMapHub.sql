/*
 Migration 090: Supplier and Customer cards for the IFS map center (MES.IFS_MAP_CENTER).

 Supplier and customer are GLOBAL in IFS (no CONTRACT / Site), so they are NOT part of MES.vw_FVN_IfsMapHub (per Site).
 MES.vw_FVN_IfsMasterMapHub returns one row per global stage with the same Total / Mapped / Pending contract:

   SUPPLIER  Total   = rows of IFS.FVN_Supplier
             Mapped  = suppliers that already have a FVN-owned 5-character LOT token (MES.FVN_SupplierIdentity.SupplierId5)
             Pending = Total - Mapped
   CUSTOMER  Total   = customers present in IFS.FVN_Customer
             Mapped  = ACTIVE rows of MES.FVN_CustomerMap that have a delivery profile (ConfigKey) and still exist in IFS
             Pending = ACTIVE map rows that need attention: no delivery profile yet, or the customer vanished from IFS
             (an IFS customer PCTP never works with is neither mapped nor pending: sync never creates a map row, see 089)

 Read-only view; no data is changed. Apply after 089 in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57800, 'Migration 090 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 57801, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089')
    THROW 57802, 'Migration 089 (IFS customer sync and customer map) must be applied before 090.', 1;
IF OBJECT_ID(N'IFS.FVN_Supplier', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_SupplierIdentity', N'U') IS NULL
    THROW 57803, 'Supplier objects are missing. Apply migrations 028 and 029 first.', 1;
GO

CREATE VIEW MES.vw_FVN_IfsMasterMapHub
AS
SELECT CAST(NULL AS nvarchar(30)) AS SiteCode,
       CAST(N'SUPPLIER' AS nvarchar(30)) AS StageCode,
       CAST(7 AS int) AS StageOrder,
       COUNT(*) AS TotalCount,
       SUM(CASE WHEN si.SupplierId5 IS NOT NULL THEN 1 ELSE 0 END) AS MappedCount,
       SUM(CASE WHEN si.SupplierId5 IS NULL THEN 1 ELSE 0 END) AS PendingCount,
       MAX(s.SyncedAtUtc) AS LastSyncUtc
FROM IFS.FVN_Supplier AS s
LEFT JOIN MES.FVN_SupplierIdentity AS si ON si.SupplierCode = s.SupplierCode
UNION ALL
SELECT CAST(NULL AS nvarchar(30)), CAST(N'CUSTOMER' AS nvarchar(30)), CAST(8 AS int),
       (SELECT COUNT(*) FROM IFS.FVN_Customer WHERE IsPresentInIfs = 1),
       (SELECT COUNT(*) FROM MES.FVN_CustomerMap AS m
         WHERE m.IsActive = 1 AND m.ConfigKey IS NOT NULL
           AND EXISTS (SELECT 1 FROM IFS.FVN_Customer AS c WHERE c.CustomerNo = m.CustomerNo AND c.IsPresentInIfs = 1)),
       (SELECT COUNT(*) FROM MES.FVN_CustomerMap AS m
         WHERE m.IsActive = 1
           AND (m.ConfigKey IS NULL
                OR NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer AS c WHERE c.CustomerNo = m.CustomerNo AND c.IsPresentInIfs = 1))),
       (SELECT MAX(SyncedAtUtc) FROM IFS.FVN_Customer);
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '090')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('090', N'IFS map center: supplier and customer global stages');
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '090';
GO
