/*
 Read-only diagnostics for migration 234. Run on DB57 (FVN_PCTP) BEFORE applying 234.
 1) Cartons whose quantity differs from the canonical PART stock (expected empty, except tems received before migration 224 and not back-filled).
 2) Received tems whose QR collides with a carton created by split/merge (the bug fixed by 234). Any row here needs a manual decision:
    the received quantity was added onto the split/merge carton by usp_FVN_ComponentLot_SyncTemHandlingUnit.
*/
SET NOCOUNT ON;

-- 1. Carton balance vs canonical PART stock, per LOT.
WITH hu AS (
  SELECT SiteCode, PartNo, MaterialLotId, SUM(PartNotIssuedQty) AS HuPartQty
  FROM MES.vw_FVN_HandlingUnitWipBalance
  WHERE HandlingUnitStatus = 'SEALED'
  GROUP BY SiteCode, PartNo, MaterialLotId),
inv AS (
  SELECT ib.SiteCode, ib.PartNo, ib.MaterialLotId, SUM(ib.OnHandQty) AS InvPartQty
  FROM MES.FVN_InventoryBalance ib
  JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = ib.SiteCode AND la.LocationNo = ib.LocationNo
   AND la.AreaCount = 1 AND la.AreaCode = 'PART'
  GROUP BY ib.SiteCode, ib.PartNo, ib.MaterialLotId)
SELECT COALESCE(h.SiteCode, i.SiteCode) AS SiteCode, COALESCE(h.PartNo, i.PartNo) AS PartNo,
       ml.LotNo, ISNULL(h.HuPartQty, 0) AS TheoThung, ISNULL(i.InvPartQty, 0) AS TheoTonChuan
FROM hu h
FULL JOIN inv i ON i.SiteCode = h.SiteCode AND i.PartNo = h.PartNo AND i.MaterialLotId = h.MaterialLotId
LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = COALESCE(h.MaterialLotId, i.MaterialLotId)
WHERE ISNULL(h.HuPartQty, 0) <> ISNULL(i.InvPartQty, 0);

-- 2. Received tem QR that is also the QR of a split/merge target carton.
SELECT c.SiteCode, c.QrPayload, c.ComponentLotId, c.ReceivedQty, h.HandlingUnitId, l.SplitMergeId
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_HandlingUnit h ON h.QrPayload = c.QrPayload
JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.HandlingUnitId = h.HandlingUnitId AND l.LineRole = 'TARGET';
