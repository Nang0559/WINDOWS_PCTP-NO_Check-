/*
 Migration 245: where a manufactured part goes when production finishes (IFS default location).

 Business rule (confirmed):
   1. Production receives into the part's IFS MANUFACTURING default location (normally 30-WIP).
   2. The "Nhập kho thành phẩm" screen then moves the goods to FG warehouse 40/50/60/70.
      That second step is chosen by the operator / setup; the part default location does not carry it.
 So this view answers step 1 only. PICKING defaults are informational.
 It must not be used to block a slot on the finished-goods receipt screen.

 ReceiptStatus: READY, NO_MANUFACTURING_DEFAULT, AMBIGUOUS_MANUFACTURING_DEFAULT, or the
 resolver status of 244 (LOCATION_NOT_SYNCED, WAREHOUSE_NOT_MAPPED, ...).

 Apply after 244. Read-only (one view). Re-runnable: replaces an earlier 245 definition.
 SQL Server 2016 compatible.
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

/* One batch + transaction: a failed ALTER VIEW can never be recorded as applied. */
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_PartProductionReceiptDestination', N'V') IS NULL
        EXEC(N'CREATE VIEW MES.vw_FVN_PartProductionReceiptDestination AS SELECT 1 AS X;');

    EXEC(N'
    ALTER VIEW MES.vw_FVN_PartProductionReceiptDestination
    AS
    WITH D AS
    (
        SELECT SiteCode, PartNo, LocationType, LocationNo, IfsWarehouseCode, WarehouseId,
               WarehouseName, AreaCode, ResolutionStatus, SyncedAtUtc,
               COUNT(*) OVER (PARTITION BY SiteCode, PartNo, LocationType) AS TypeCount,
               ROW_NUMBER() OVER (PARTITION BY SiteCode, PartNo, LocationType ORDER BY LocationNo) AS RowNo
        FROM MES.vw_FVN_InventoryPartDefaultPutaway
    )
    SELECT
        ip.SiteCode,
        ip.PartNo,
        ip.TypeCodeDb,
        CAST(CASE WHEN ip.TypeCodeDb IN (N''1'', N''2'') THEN 1 ELSE 0 END AS bit) AS IsManufacturedPart,
        CASE WHEN m.PartNo IS NULL THEN ''NO_MANUFACTURING_DEFAULT''
             WHEN m.TypeCount > 1 THEN ''AMBIGUOUS_MANUFACTURING_DEFAULT''
             ELSE m.ResolutionStatus END AS ReceiptStatus,
        CASE WHEN m.TypeCount = 1 THEN m.LocationNo END AS ReceiptLocationNo,
        CASE WHEN m.TypeCount = 1 THEN m.IfsWarehouseCode END AS ReceiptIfsWarehouseCode,
        CASE WHEN m.TypeCount = 1 THEN m.WarehouseId END AS ReceiptWarehouseId,
        CASE WHEN m.TypeCount = 1 THEN m.WarehouseName END AS ReceiptWarehouseName,
        CASE WHEN m.TypeCount = 1 THEN m.AreaCode END AS ReceiptAreaCode,
        CASE WHEN p.TypeCount = 1 THEN p.LocationNo END AS PickingLocationNo,
        ISNULL(m.TypeCount, 0) AS ManufacturingDefaultCount,
        ISNULL(p.TypeCount, 0) AS PickingDefaultCount,
        m.SyncedAtUtc
    FROM IFS.FVN_InventoryPart AS ip
    LEFT JOIN D AS m ON m.SiteCode = ip.SiteCode AND m.PartNo = ip.PartNo
                    AND m.LocationType = ''MANUFACTURING'' AND m.RowNo = 1
    LEFT JOIN D AS p ON p.SiteCode = ip.SiteCode AND p.PartNo = ip.PartNo
                    AND p.LocationType = ''PICKING'' AND p.RowNo = 1;');

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
        INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
        VALUES ('245', N'IFS default location: production receipt location per part (MANUFACTURING default)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

-- Diagnostic only: manufactured parts by receipt status / warehouse.
SELECT SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode, ReceiptAreaCode, COUNT_BIG(*) AS PartCount
FROM MES.vw_FVN_PartProductionReceiptDestination
WHERE IsManufacturedPart = 1
GROUP BY SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode, ReceiptAreaCode
ORDER BY SiteCode, ReceiptStatus, ReceiptIfsWarehouseCode;
GO
