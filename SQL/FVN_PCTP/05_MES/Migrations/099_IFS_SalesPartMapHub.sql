/*
 Migration 099: Sales Part and Sales Part Cross Reference cards for the IFS map center (MES.IFS_MAP_CENTER).

 Both entities belong to a Site (IFS CONTRACT), so they are returned per Site, with the same contract as MES.vw_FVN_IfsMapHub
 (SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc). MES.vw_FVN_IfsMapHub itself is NOT changed.

   SALES_PART            (stage 9)   Total   = Sales Parts present in IFS for the Site
                                     Mapped  = CheckStatus OK (the Inventory Part it points to exists in IFS.FVN_InventoryPart)
                                     Pending = NO_INVENTORY_LINK / INVENTORY_PART_NOT_SYNCED
   SALES_PART_CROSS_REF  (stage 10)  Total   = active customer cross references for the Site
                                     Mapped  = ResolveStatus UNIQUE (customer code -> exactly one Sales Part -> existing Inventory Part)
                                     Pending = AMBIGUOUS / NO_SALES_PART / NO_INVENTORY_PART

 Read only; nothing is changed. Apply after 097 in FVN_PCTP. Re-runnable.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 57830, 'Migration 099 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    THROW 57831, 'Migration 097 (IFS Sales Part) must be applied before 099.', 1;
GO

DECLARE @ViewDefinition nvarchar(max) = N'
CREATE VIEW MES.vw_FVN_IfsSalesMapHub
AS
SELECT s.SiteCode,
       CAST(N''SALES_PART'' AS nvarchar(30)) AS StageCode,
       CAST(9 AS int) AS StageOrder,
       COUNT(*) AS TotalCount,
       SUM(CASE WHEN s.CheckStatus = ''OK'' THEN 1 ELSE 0 END) AS MappedCount,
       SUM(CASE WHEN s.CheckStatus <> ''OK'' THEN 1 ELSE 0 END) AS PendingCount,
       MAX(s.SyncedAtUtc) AS LastSyncUtc
FROM MES.vw_FVN_SalesPartStatus AS s
WHERE s.IsPresentInIfs = 1
GROUP BY s.SiteCode
UNION ALL
SELECT r.SiteCode,
       CAST(N''SALES_PART_CROSS_REF'' AS nvarchar(30)),
       CAST(10 AS int),
       COUNT(*),
       SUM(CASE WHEN r.ResolveStatus = ''UNIQUE'' THEN 1 ELSE 0 END),
       SUM(CASE WHEN r.ResolveStatus <> ''UNIQUE'' THEN 1 ELSE 0 END),
       MAX(r.SyncedAtUtc)
FROM MES.vw_FVN_CustomerPartResolve AS r
GROUP BY r.SiteCode;';
IF OBJECT_ID(N'MES.vw_FVN_IfsSalesMapHub', N'V') IS NULL
    EXEC(@ViewDefinition);
ELSE
    EXEC(REPLACE(@ViewDefinition, N'CREATE VIEW', N'ALTER VIEW'));
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '099')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('099', N'IFS map center: Sales Part and Sales Part Cross Reference stages per Site');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '099';
GO
