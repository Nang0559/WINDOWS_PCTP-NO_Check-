/* Read-only verification for migration 227. Run after 227 and after replacement deliveries. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61390,'Run this diagnostic in FVN_PCTP.',1;

IF COL_LENGTH(N'dbo.FVN_HangChoGiao',N'PhieuTraHangCTId') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_LotReplacementTicketLot',N'V') IS NULL
BEGIN
    SELECT 'MISSING_227_OBJECTS' AS CheckName;
    RETURN;
END;

-- 1. Every non-NULL line key must point to the same site, ticket and factory PartNo.
SELECT h.Id AS HangChoGiaoId,h.SiteCode,h.PhieuKhachTraId,h.PhieuTraHangCTId,h.PartNo,
       ct.PhieuTraHangId AS LinkedTicketId,ct.PartNo AS LinkedPartNo,ct.MaterialLotId
FROM dbo.FVN_HangChoGiao h
LEFT JOIN dbo.FVN_PhieuTraHangCT ct
  ON ct.SiteCode=h.SiteCode AND ct.Id=h.PhieuTraHangCTId
WHERE h.PhieuTraHangCTId IS NOT NULL
  AND (ct.Id IS NULL OR ct.PhieuTraHangId<>h.PhieuKhachTraId OR ct.PartNo<>h.PartNo);

-- 2. Link-scope totals. LINE rows must have a key; TICKET rows must not.
SELECT LinkScope,
       COUNT_BIG(*) AS EvidenceRows,
       COUNT(DISTINCT ReturnTicketId) AS TicketCount,
       COUNT(DISTINCT ReturnLineId) AS ReturnLineCount,
       COUNT(DISTINCT CASE WHEN LinkRole='ORIGINAL' THEN MaterialLotId END) AS OriginalLots,
       COUNT(DISTINCT CASE WHEN LinkRole='REPLACEMENT' THEN MaterialLotId END) AS ReplacementLots
FROM MES.vw_FVN_LotReplacementTicketLot
GROUP BY LinkScope
ORDER BY LinkScope;

SELECT SiteCode,ReturnTicketId,ReturnLineId,LinkScope,PartNo,
       COUNT(DISTINCT CASE WHEN LinkRole='ORIGINAL' THEN MaterialLotId END) AS OriginalLotCount,
       COUNT(DISTINCT CASE WHEN LinkRole='REPLACEMENT' THEN MaterialLotId END) AS ReplacementLotCount,
       SUM(CASE WHEN LinkRole='ORIGINAL' THEN Quantity ELSE 0 END) AS ReturnedQty,
       SUM(CASE WHEN LinkRole='REPLACEMENT' THEN Quantity ELSE 0 END) AS ReplacementQty
FROM MES.vw_FVN_LotReplacementTicketLot
GROUP BY SiteCode,ReturnTicketId,ReturnLineId,LinkScope,PartNo
ORDER BY SiteCode,ReturnTicketId,PartNo,LinkScope,ReturnLineId;

-- 3. Rows left at ticket scope are intentionally unresolved; they must not be auto-linked by choosing a LOT.
SELECT h.SiteCode,h.PhieuKhachTraId,h.PartNo,COUNT_BIG(*) AS QueuedRows,
       COUNT(DISTINCT h.MaterialLotId) AS ReplacementLotCount,
       COUNT(DISTINCT ct.Id) AS ReturnLineCount
FROM dbo.FVN_HangChoGiao h
JOIN dbo.FVN_PhieuTraHangCT ct
  ON ct.SiteCode=h.SiteCode AND ct.PhieuTraHangId=h.PhieuKhachTraId AND ct.PartNo=h.PartNo
WHERE h.PhieuKhachTraId IS NOT NULL AND h.PhieuTraHangCTId IS NULL
GROUP BY h.SiteCode,h.PhieuKhachTraId,h.PartNo
ORDER BY h.SiteCode,h.PhieuKhachTraId,h.PartNo;
