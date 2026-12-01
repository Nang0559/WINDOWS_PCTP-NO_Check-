/*
 Migration 125: one read-only view that shows the THREE part-code layers side by side, with the Bravo Item ID LOT.

   Sales Part (CatalogNo) -> Customer (CustomerNo / CustomerPartNo, IFS Sales Part Cross Reference) -> Inventory Part (factory) -> ItemId5 (Bravo B20Item.Id)

 One row per (Site, CatalogNo, FactoryPartNo, Customer). A Sales Part / variant without a customer cross reference still gets ONE row
 (CustomerNo / CustomerPartNo NULL). Used by the "XEM 3 MA" screen and its Excel export. Writes nothing.
 Apply after 124 in FVN_PCTP. Re-runnable.
 Rollback: DROP VIEW MES.vw_FVN_PartCodeThreeLayer; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '125';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55460, 'Migration 125 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '122')
    THROW 55461, 'Migration 122 must be applied before 125.', 1;
IF OBJECT_ID(N'MES.vw_FVN_PartCodeTriple', N'V') IS NULL
    THROW 55462, 'MES.vw_FVN_PartCodeTriple is missing (migration 122).', 1;
GO
IF OBJECT_ID(N'MES.vw_FVN_PartCodeThreeLayer', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_PartCodeThreeLayer AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_PartCodeThreeLayer
AS
SELECT t.SiteCode,
       t.CatalogNo,
       t.CustomerNo,
       t.CustomerPartNo,
       t.FactoryPartNo,
       t.MappingSource,
       t.IsAvailable,
       t.IsActive,
       m.LegacyItemId5 AS ItemId5,
       CONVERT(varchar(20), CASE WHEN t.IsAvailable = 1 AND t.IsActive = 1
                                 THEN CASE WHEN m.LegacyItemId5 IS NULL THEN 'MISSING_ITEM_ID' ELSE 'OK' END
                                 ELSE 'INACTIVE' END) AS ItemIdStatus
FROM MES.vw_FVN_PartCodeTriple AS t
LEFT JOIN MES.FVN_ProductionLotItemCodeMap AS m
       ON m.SiteCode = t.SiteCode AND m.PartNo = t.FactoryPartNo;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '125')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('125', N'View MES.vw_FVN_PartCodeThreeLayer: Sales Part / Customer part / Inventory Part / ItemId5 side by side');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '125';
GO
