/*
 Migration 245: production receipt destination per inventory part (from the IFS default location sync).

 Why:
   243/244 mirror IFSAPP.INVENTORY_PART_DEF_LOC row by row. MES.vw_FVN_InventoryPartDefaultPutaway
   lists every default (PICKING / MANUFACTURING / ...) but gives no single answer to
   "after a shop order / production lot finishes, which PCTP warehouse does this part go to?".

 Rule (IFS convention, read-only, no guessing):
   - MANUFACTURING default = the production-line location where the part is made / consumed.
     It is reported as ProductionLocationNo and is NEVER used as the receipt destination.
   - PICKING default       = the stock location of the part = receipt destination.
   - One part may hold several PICKING defaults. They must all resolve to ONE PCTP warehouse,
     otherwise ReceiptStatus = 'AMBIGUOUS_PICKING_DEFAULT'.
   - No PICKING default    -> ReceiptStatus = 'NO_PICKING_DEFAULT'. The destination is then not
     defined by IFS and must be fixed in IFS (Inventory Part > Default Locations), not in PCTP.
   - The view never infers a warehouse from names, customer, or AreaCode.

 What:
   - MES.vw_FVN_PartProductionReceiptDestination: one row per (SiteCode, PartNo) of
     IFS.FVN_InventoryPart with ReceiptStatus, receipt warehouse / AreaCode, production location.
   - IsReceiptEnforceable = 1 only when ReceiptStatus = 'READY'. The FG receipt screen
     (NhapTpReceivingService) refuses a slot of another warehouse only in that case.

 Apply after 244, then deploy the application. Read-only: no table, no data change.
 SQL Server 2016 compatible (stub + ALTER, no CREATE OR ALTER, no STRING_AGG).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57990, N'Migration 245 chỉ chạy trong FVN_PCTP.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '244')
    THROW 57991, N'Cần chạy migration 244 trước migration 245.', 1;

IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway', N'V') IS NULL
   OR OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL
    THROW 57992, N'Thiếu MES.vw_FVN_InventoryPartDefaultPutaway (244) hoặc IFS.FVN_InventoryPart.', 1;

IF COL_LENGTH(N'IFS.FVN_InventoryPart', N'SiteCode') IS NULL
   OR COL_LENGTH(N'IFS.FVN_InventoryPart', N'PartNo') IS NULL
   OR COL_LENGTH(N'IFS.FVN_InventoryPart', N'TypeCodeDb') IS NULL
    THROW 57993, N'IFS.FVN_InventoryPart thiếu SiteCode / PartNo / TypeCodeDb.', 1;

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
    RETURN;
GO

SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'MES.vw_FVN_PartProductionReceiptDestination', N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_PartProductionReceiptDestination AS SELECT 1 AS X;');
GO

ALTER VIEW MES.vw_FVN_PartProductionReceiptDestination
AS
WITH Picking AS
(
    SELECT
        d.SiteCode,
        d.PartNo,
        COUNT_BIG(*)                                                            AS PickingDefaultCount,
        SUM(CASE WHEN d.ResolutionStatus = 'READY' THEN 1 ELSE 0 END)           AS PickingReadyCount,
        COUNT(DISTINCT d.WarehouseId)                                           AS PickingWarehouseCount,
        MIN(d.WarehouseId)                                                      AS WarehouseId,
        MIN(d.LocationNo)                                                       AS LocationNo,
        MIN(d.IfsWarehouseCode)                                                 AS IfsWarehouseCode,
        /* Worst status first so a non-ready row is never hidden behind a ready one. */
        MIN(CASE d.ResolutionStatus
                WHEN 'LOCATION_NOT_SYNCED'       THEN '1LOCATION_NOT_SYNCED'
                WHEN 'LOCATION_INACTIVE'         THEN '2LOCATION_INACTIVE'
                WHEN 'WAREHOUSE_NOT_MAPPED'      THEN '3WAREHOUSE_NOT_MAPPED'
                WHEN 'WAREHOUSE_INACTIVE'        THEN '4WAREHOUSE_INACTIVE'
                WHEN 'WAREHOUSE_AREA_UNASSIGNED' THEN '5WAREHOUSE_AREA_UNASSIGNED'
                ELSE '9READY' END)                                              AS WorstStatusKey
    FROM MES.vw_FVN_InventoryPartDefaultPutaway AS d
    WHERE d.LocationType = 'PICKING'
    GROUP BY d.SiteCode, d.PartNo
),
Manufacturing AS
(
    SELECT d.SiteCode, d.PartNo,
           COUNT_BIG(*)     AS ManufacturingDefaultCount,
           MIN(d.LocationNo) AS ProductionLocationNo
    FROM MES.vw_FVN_InventoryPartDefaultPutaway AS d
    WHERE d.LocationType = 'MANUFACTURING'
    GROUP BY d.SiteCode, d.PartNo
),
Resolved AS
(
    SELECT
        ip.SiteCode,
        ip.PartNo,
        ip.TypeCodeDb,
        CASE WHEN ip.TypeCodeDb IN (N'1', N'2') THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsManufacturedPart,
        m.ProductionLocationNo,
        ISNULL(m.ManufacturingDefaultCount, 0) AS ManufacturingDefaultCount,
        ISNULL(p.PickingDefaultCount, 0)       AS PickingDefaultCount,
        CASE
            WHEN p.PartNo IS NULL                     THEN 'NO_PICKING_DEFAULT'
            WHEN p.PickingWarehouseCount > 1          THEN 'AMBIGUOUS_PICKING_DEFAULT'
            WHEN p.WorstStatusKey <> '9READY'         THEN SUBSTRING(p.WorstStatusKey, 2, 40)
            ELSE 'READY'
        END AS ReceiptStatus,
        CASE WHEN p.PickingWarehouseCount = 1 THEN p.LocationNo       END AS ReceiptLocationNo,
        CASE WHEN p.PickingWarehouseCount = 1 THEN p.IfsWarehouseCode END AS ReceiptIfsWarehouseCode,
        CASE WHEN p.PickingWarehouseCount = 1 THEN p.WarehouseId      END AS ReceiptWarehouseId
    FROM IFS.FVN_InventoryPart AS ip
    LEFT JOIN Picking       AS p ON p.SiteCode = ip.SiteCode AND p.PartNo = ip.PartNo
    LEFT JOIN Manufacturing AS m ON m.SiteCode = ip.SiteCode AND m.PartNo = ip.PartNo
)
SELECT
    r.SiteCode,
    r.PartNo,
    r.TypeCodeDb,
    r.IsManufacturedPart,
    r.ProductionLocationNo,
    r.ManufacturingDefaultCount,
    r.PickingDefaultCount,
    r.ReceiptStatus,
    r.ReceiptLocationNo,
    r.ReceiptIfsWarehouseCode,
    r.ReceiptWarehouseId,
    w.Name     AS ReceiptWarehouseName,
    w.AreaCode AS ReceiptAreaCode,
    CASE WHEN r.ReceiptStatus = 'READY' AND w.AreaCode = 'FG' THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsFgReceipt,
    CASE WHEN r.ReceiptStatus = 'READY' THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsReceiptEnforceable
FROM Resolved AS r
LEFT JOIN dbo.FVN_Warehouse AS w
  ON w.SiteCode = r.SiteCode
 AND w.WarehouseId = r.ReceiptWarehouseId;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('245', N'IFS default location: one production receipt destination per part (PICKING default), MANUFACTURING = production location');
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '245';

-- Diagnostic only: manufactured parts by receipt status / warehouse.
SELECT SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode, ReceiptAreaCode, COUNT_BIG(*) AS PartCount
FROM MES.vw_FVN_PartProductionReceiptDestination
WHERE IsManufacturedPart = 1
GROUP BY SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode, ReceiptAreaCode
ORDER BY SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode;
GO