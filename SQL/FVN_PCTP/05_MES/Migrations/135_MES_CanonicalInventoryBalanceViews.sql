/*
 Migration 135: canonical inventory read model.
 Prerequisite: 025 (canonical inventory posting adapter) and 129 (MaterialLotId standard).
 Purpose:
   - MES.FVN_InventoryBalance is the only quantity authority.
   - A LOT may have multiple location balances; total LOT quantity is aggregated from them.
   - FIFO date is the earliest posted receipt/production receipt/return transaction.
   - dbo.FVN_STOCKTP and dbo.FVN_SlotLot are explicitly NOT consulted.
 SQL Server 2016 compatible. No stock data is migrated or modified.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58500,N'Migration 135 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58501,N'Run MES migrations 000..013 first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='129')
    THROW 58502,N'Migration 129 (MaterialLotId standard) is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
    THROW 58503,N'Migration 025 (canonical MES inventory posting) is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    RETURN;
GO

/* One row per canonical LOT and physical MES location/state.
   This view does not persist or duplicate quantities. */
IF OBJECT_ID(N'MES.vw_FVN_InventoryLocationBalance',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_InventoryLocationBalance;
GO
CREATE VIEW MES.vw_FVN_InventoryLocationBalance
AS
SELECT
    b.SiteCode,
    b.PartNo,
    ml.LotNo,
    b.MaterialLotId,
    b.LocationNo,
    b.StockState,
    b.OnHandQty,
    b.ReservedQty,
    b.OnHandQty-b.ReservedQty AS AvailableQty,
    ml.LotType,
    ml.LotStatus,
    ml.ManufacturedDate,
    ml.ExpiryDate,
    ml.CreatedAtUtc AS LotCreatedAtUtc
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode=b.SiteCode
   AND ml.PartNo=b.PartNo
   AND ml.MaterialLotId=b.MaterialLotId;
GO

/* One row per LOT. FIFOAt is derived from the canonical movement ledger,
   not from legacy StockTP/SlotLot import timestamps or the textual LotNo. */
IF OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_InventoryLotBalance;
GO
CREATE VIEW MES.vw_FVN_InventoryLotBalance
AS
SELECT
    b.SiteCode,
    b.PartNo,
    ml.LotNo,
    b.MaterialLotId,
    SUM(b.OnHandQty) AS OnHandQty,
    SUM(b.ReservedQty) AS ReservedQty,
    SUM(b.OnHandQty-b.ReservedQty) AS NetAvailableQty,
    SUM(CASE WHEN b.StockState IN ('AVAILABLE','FG')
             THEN b.OnHandQty-b.ReservedQty ELSE CONVERT(decimal(19,6),0) END) AS FifoAvailableQty,
    MIN(CASE WHEN tx.FirstReceiptAtUtc IS NOT NULL THEN tx.FirstReceiptAtUtc
             ELSE ml.CreatedAtUtc END) AS FifoAtUtc,
    ml.LotType,
    ml.LotStatus,
    ml.ManufacturedDate,
    ml.ExpiryDate
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode=b.SiteCode
   AND ml.PartNo=b.PartNo
   AND ml.MaterialLotId=b.MaterialLotId
OUTER APPLY
(
    SELECT MIN(t.TransactionAtUtc) AS FirstReceiptAtUtc
    FROM MES.FVN_InventoryTransaction t
    WHERE t.SiteCode=b.SiteCode
      AND t.PartNo=b.PartNo
      AND t.MaterialLotId=b.MaterialLotId
      AND t.MovementType IN ('RECEIPT','PROD_RECEIPT','RETURN')
) tx
GROUP BY
    b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,
    ml.LotType,ml.LotStatus,ml.ManufacturedDate,ml.ExpiryDate,ml.CreatedAtUtc;
GO

/* Index the actual balance key for lot/location reads and guarded movement posting.
   PK already covers the full key; this filtered index accelerates available stock scans. */
IF NOT EXISTS
(
    SELECT 1 FROM sys.indexes
    WHERE object_id=OBJECT_ID(N'MES.FVN_InventoryBalance')
      AND name=N'IX_FVN_InventoryBalance_FifoScan'
)
    CREATE NONCLUSTERED INDEX IX_FVN_InventoryBalance_FifoScan
    ON MES.FVN_InventoryBalance(SiteCode,PartNo,StockState,MaterialLotId,LocationNo)
    INCLUDE(OnHandQty,ReservedQty);
GO

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('135',N'Canonical inventory balance views and FIFO date');
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='135';
GO
