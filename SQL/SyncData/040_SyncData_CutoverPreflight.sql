/*
  040 - Read-only cutover preflight and reconciliation report.
  This script never writes inventory, ledger, delivery, slot or carton tables.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65040, N'Run this script only in FVN_PCTP.', 1;

DECLARE @RunId uniqueidentifier = NULL; -- paste RunId returned by 010
IF @RunId IS NULL THROW 65041, N'Set @RunId before running 040.', 1;
IF NOT EXISTS (SELECT 1 FROM SyncData.Run WHERE RunId=@RunId)
    THROW 65042, N'RunId does not exist.', 1;

SELECT r.RunId,r.RunStatus,r.SiteCode,r.WarehouseCode,r.RackName,r.CutoverAt,
       COUNT_BIG(s.SourceRowId) AS TotalStagedRows
FROM SyncData.Run r
LEFT JOIN SyncData.SourceRow s ON s.RunId=r.RunId
WHERE r.RunId=@RunId
GROUP BY r.RunId,r.RunStatus,r.SiteCode,r.WarehouseCode,r.RackName,r.CutoverAt;

;WITH Stock AS
(
    SELECT
        LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.PART'))) AS LegacyPartCode,
        LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.LOT'))) AS LegacyLotNo,
        TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLNHAP')) AS QtyIn,
        TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLXUAT')) AS QtyOut,
        TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLCONLAI')) AS QtyRemaining
    FROM SyncData.SourceRow
    WHERE RunId=@RunId AND SourceTable=N'STOCKTP'
)
SELECT LegacyPartCode,COUNT_BIG(*) AS SourceRows,
       COUNT(DISTINCT LegacyLotNo) AS DistinctLots,
       SUM(QtyIn) AS SumLegacyQtyIn,
       SUM(QtyOut) AS SumLegacyQtyOut,
       SUM(QtyRemaining) AS SumLegacyQtyRemaining,
       SUM(CASE WHEN QtyRemaining<0 THEN 1 ELSE 0 END) AS NegativeRemainingRows,
       SUM(CASE WHEN QtyRemaining IS NULL THEN 1 ELSE 0 END) AS MissingRemainingRows
FROM Stock
GROUP BY LegacyPartCode
ORDER BY LegacyPartCode;

SELECT
    COUNT_BIG(*) AS StockTpRows,
    COUNT(DISTINCT CONCAT(JSON_VALUE(PayloadJson,N'$.PART'),N'|',JSON_VALUE(PayloadJson,N'$.LOT'))) AS DistinctPartLotPairs,
    SUM(CASE WHEN TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLNHAP')) IS NULL THEN 1 ELSE 0 END) AS InvalidQtyInRows,
    SUM(CASE WHEN TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLXUAT')) IS NULL THEN 1 ELSE 0 END) AS InvalidQtyOutRows,
    SUM(CASE WHEN TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLCONLAI')) IS NULL THEN 1 ELSE 0 END) AS InvalidQtyRemainingRows
FROM SyncData.SourceRow
WHERE RunId=@RunId AND SourceTable=N'STOCKTP';

SELECT m.LegacyPartCode,m.TargetPartNo,m.MappingMethod,m.Approved,m.ApprovedBy
FROM SyncData.PartMap m
WHERE m.SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
ORDER BY m.LegacyPartCode;

SELECT l.LegacyPartCode,l.LegacyLotNo,l.TargetPartNo,l.TargetLotNo,l.MappingStatus,l.Approved
FROM SyncData.LotMap l
WHERE l.SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
ORDER BY l.LegacyPartCode,l.LegacyLotNo;

SELECT RejectCode,COUNT_BIG(*) AS OpenRejects
FROM SyncData.Reject
WHERE RunId=@RunId AND ResolvedAtUtc IS NULL
GROUP BY RejectCode ORDER BY RejectCode;

/* Exact A0 / Slot 1 validation. A count other than one is a hard stop, not an invitation to guess SlotId. */
SELECT w.SiteCode,w.Name AS WarehouseName,r.RackName,s.SlotId,s.SlotNumber,
       sm.LocationNo,ar.AreaCode,
       CASE WHEN sm.SlotId IS NOT NULL AND ar.AreaCode='FG' THEN 1 ELSE 0 END AS IsMappedFgSlot
FROM dbo.FVN_Warehouse w
JOIN dbo.FVN_Rack r ON r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.IsActive=1
JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
LEFT JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId AND ar.IsActive=1
WHERE w.SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
  AND w.Name=(SELECT WarehouseCode FROM SyncData.Run WHERE RunId=@RunId)
  AND r.RackName=(SELECT RackName FROM SyncData.Run WHERE RunId=@RunId)
  AND s.SlotNumber=1;

SELECT
    (SELECT COUNT_BIG(*) FROM SyncData.PartMap
      WHERE SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId) AND Approved=0) AS UnapprovedPartMaps,
    (SELECT COUNT_BIG(*) FROM SyncData.LotMap
      WHERE SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
        AND (Approved=0 OR MappingStatus<>'READY')) AS UnapprovedOrPendingLotMaps,
    (SELECT COUNT_BIG(*) FROM SyncData.Reject
      WHERE RunId=@RunId AND ResolvedAtUtc IS NULL) AS OpenRejects;
GO
