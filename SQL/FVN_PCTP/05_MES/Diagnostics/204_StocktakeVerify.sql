/*
 Diagnostic 204: MES stocktake deployment and ledger reconciliation.
 Read-only. Run in FVN_PCTP after migration 204.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58490,N'Chỉ chạy diagnostic trong FVN_PCTP.',1;

SELECT MigrationVersion,MigrationName,AppliedAtUtc,AppliedBy
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204';

SELECT OBJECT_ID(N'MES.FVN_StocktakeHeader',N'U') AS StocktakeHeaderObjectId,
       OBJECT_ID(N'MES.FVN_StocktakeLine',N'U') AS StocktakeLineObjectId,
       OBJECT_ID(N'MES.FVN_StocktakeEvent',N'U') AS StocktakeEventObjectId,
       OBJECT_ID(N'MES.vw_FVN_StocktakeSummary',N'V') AS StocktakeSummaryViewObjectId,
       OBJECT_ID(N'MES.usp_FVN_Stocktake_Create',N'P') AS CreateProcedureObjectId,
       OBJECT_ID(N'MES.usp_FVN_Stocktake_ApproveAndPost',N'P') AS ApproveProcedureObjectId;

SELECT SiteCode,AreaCode,Status,COUNT(*) AS StocktakeCount
FROM MES.FVN_StocktakeHeader
GROUP BY SiteCode,AreaCode,Status
ORDER BY SiteCode,AreaCode,Status;

SELECT h.StocktakeNo,h.SiteCode,h.AreaCode,h.Status,h.SnapshotAtUtc,
       COUNT(l.StocktakeLineId) AS LineCount,
       SUM(CASE WHEN l.CountedQty IS NULL THEN 1 ELSE 0 END) AS PendingCount,
       SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty<>0 THEN 1 ELSE 0 END) AS VarianceCount,
       SUM(CASE WHEN l.CountedQty IS NOT NULL THEN l.VarianceQty ELSE 0 END) AS NetVariance
FROM MES.FVN_StocktakeHeader h
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
GROUP BY h.StocktakeNo,h.SiteCode,h.AreaCode,h.Status,h.SnapshotAtUtc
ORDER BY h.SnapshotAtUtc DESC;

-- Every posted variance must have exactly one canonical InventoryTransaction reference.
SELECT l.StocktakeLineId,l.StocktakeId,l.PartNo,l.LotNo,l.LocationNo,l.StockState,
       l.ExpectedQty,l.CountedQty,l.VarianceQty,l.InventoryTransactionId,
       t.MovementType,t.Quantity,t.IdempotencyKey
FROM MES.FVN_StocktakeLine l
LEFT JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=l.InventoryTransactionId
WHERE (l.VarianceQty=0 AND l.InventoryTransactionId IS NOT NULL)
   OR (l.VarianceQty<>0 AND EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader h WHERE h.StocktakeId=l.StocktakeId AND h.Status='POSTED')
       AND l.InventoryTransactionId IS NULL)
   OR (l.InventoryTransactionId IS NOT NULL AND t.InventoryTransactionId IS NULL)
ORDER BY l.StocktakeId,l.StocktakeLineId;

-- Check that no A0 warehouse is included in the physical scope.
SELECT h.StocktakeNo,w.Name AS WarehouseName,COUNT(l.StocktakeLineId) AS LineCount
FROM MES.FVN_StocktakeHeader h
JOIN dbo.FVN_Warehouse w ON w.SiteCode=h.SiteCode AND w.WarehouseId=h.WarehouseId
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
WHERE w.Name IN(N'KHO_AO_PART',N'KHO_AO_WIP',N'KHO_AO_NHAP_LOAT')
GROUP BY h.StocktakeNo,w.Name;
