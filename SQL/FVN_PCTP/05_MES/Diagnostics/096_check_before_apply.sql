/* 096 pre-check (read only, nothing is written). Run in FVN_PCTP after 086, before 096.
   1) Locations used by more than one active Kho  -> 096 refuses to run until each Kho has its own Location.
   2) Kho whose active Slots carry more than one area, or only some Slots have an area -> use MES.usp_FVN_Warehouse_SetArea after 096.
   3) Kho without a Location / without an area. */
SET NOCOUNT ON;
SELECT w.SiteCode, w.IfsLocationNo, COUNT(*) AS Warehouses, MIN(w.Name) AS FirstKho, MAX(w.Name) AS LastKho
FROM dbo.FVN_Warehouse AS w
WHERE w.IsActive = 1 AND w.IfsLocationNo IS NOT NULL
GROUP BY w.SiteCode, w.IfsLocationNo HAVING COUNT(*) > 1;

SELECT w.SiteCode, w.WarehouseId, w.Name AS Kho, w.IfsLocationNo,
       COUNT(s.SlotId) AS Slots,
       SUM(CASE WHEN a.SlotId IS NOT NULL THEN 1 ELSE 0 END) AS SlotsWithArea,
       COUNT(DISTINCT a.AreaCode) AS Areas, MIN(a.AreaCode) AS AreaMin, MAX(a.AreaCode) AS AreaMax
FROM dbo.FVN_Warehouse AS w
JOIN dbo.FVN_Rack AS r ON r.SiteCode = w.SiteCode AND r.WarehouseId = w.WarehouseId AND r.IsActive = 1
JOIN dbo.FVN_Slot AS s ON s.SiteCode = r.SiteCode AND s.RackId = r.RackId AND s.IsActive = 1
LEFT JOIN dbo.FVN_InventoryAreaSlot AS a ON a.SiteCode = s.SiteCode AND a.SlotId = s.SlotId AND a.IsActive = 1
WHERE w.IsActive = 1
GROUP BY w.SiteCode, w.WarehouseId, w.Name, w.IfsLocationNo
HAVING COUNT(DISTINCT a.AreaCode) > 1 OR SUM(CASE WHEN a.SlotId IS NULL THEN 1 ELSE 0 END) > 0 OR w.IfsLocationNo IS NULL
ORDER BY w.SiteCode, w.Name;

/* Stock that sits in a Location whose Slots mix areas (it would be ignored by the stock joins after 096) */
SELECT b.SiteCode, b.LocationNo, COUNT(DISTINCT ar.AreaCode) AS Areas, SUM(b.OnHandQty) AS OnHandQty
FROM MES.FVN_InventoryBalance AS b
JOIN dbo.FVN_SlotMesLocation AS sm ON sm.SiteCode = b.SiteCode AND sm.LocationNo = b.LocationNo AND sm.IsPrimary = 1 AND sm.IsActive = 1
JOIN dbo.FVN_InventoryAreaSlot AS ar ON ar.SiteCode = sm.SiteCode AND ar.SlotId = sm.SlotId AND ar.IsActive = 1
GROUP BY b.SiteCode, b.LocationNo HAVING COUNT(DISTINCT ar.AreaCode) > 1;
