/*
 Diagnostics for migration 190 (read-only). Run in FVN_PCTP BEFORE and AFTER filling MES.FVN_ProductionBomTypeConfig.
*/
SET NOCOUNT ON;

/* 1. BomTypeDb values present in the IFS mirror, with how many effective BOMs each has: decide which ones mean "manufactured". */
SELECT h.BomTypeDb, COUNT(*) AS BomHeaders, COUNT(DISTINCT h.PartNo) AS Parts,
       ISNULL(MAX(CONVERT(int, c.IsMakeBom)), 0) AS CurrentlyMake
FROM IFS.FVN_BomHeader h
LEFT JOIN MES.FVN_ProductionBomTypeConfig c ON c.BomTypeDb = h.BomTypeDb
WHERE h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= SYSUTCDATETIME()
GROUP BY h.BomTypeDb ORDER BY Parts DESC;

/* 2. Parts that would be MAKE under the 190 rule, and why. Compare with the parts you expect to be sub-assemblies. */
SELECT h.SiteCode, h.PartNo,
       CASE WHEN pp.PartNo IS NOT NULL THEN 'LEGACY_POLICY'
            WHEN c.BomTypeDb IS NOT NULL THEN 'MAKE_BOM_TYPE'
            WHEN tp.PartNo IS NOT NULL THEN 'EXPLICIT_TRACKED' END AS MakeReason
FROM (SELECT DISTINCT SiteCode, PartNo, BomTypeDb FROM IFS.FVN_BomHeader
      WHERE EffectiveOutDate IS NULL OR EffectiveOutDate >= SYSUTCDATETIME()) h
LEFT JOIN MES.FVN_ProductionPartPolicy pp ON pp.SiteCode = h.SiteCode AND pp.PartNo = h.PartNo AND pp.IsActive = 1
LEFT JOIN MES.FVN_ProductionBomTypeConfig c ON c.BomTypeDb = h.BomTypeDb AND c.IsMakeBom = 1
LEFT JOIN (SELECT DISTINCT SiteCode, PartNo FROM MES.FVN_ProductionPartTrackingPolicy
           WHERE IsActive = 1 AND TrackingMode = 'TRACKED') tp ON tp.SiteCode = h.SiteCode AND tp.PartNo = h.PartNo
WHERE pp.PartNo IS NOT NULL OR c.BomTypeDb IS NOT NULL OR tp.PartNo IS NOT NULL
ORDER BY MakeReason, h.PartNo;

/* 3. Parts with an effective BOM that are NOT make-classified, yet were MAKE in a demand generated under 189. */
SELECT DISTINCT d.SiteCode, d.ComponentPartNo
FROM MES.FVN_ComponentDemandLine d
WHERE d.SupplyMode = 'MAKE'
  AND NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionPartPolicy pp WHERE pp.SiteCode = d.SiteCode AND pp.PartNo = d.ComponentPartNo AND pp.IsActive = 1);

/* 4. Open demand whose tracking mode no longer matches today's policy (not recomputed by design). */
SELECT * FROM MES.vw_FVN_ComponentDemandPolicyDrift ORDER BY ComponentDemandId, ComponentPartNo;

/* 5. Orders whose materials were built from a pre-189 (single-level) demand. */
SELECT o.ProductionOrderId, o.OrderNo, o.ProductPartNo
FROM MES.FVN_ProductionOrder o
JOIN MES.FVN_ComponentDemandHeader h ON h.ProductionPlanLineId = o.ProductionPlanLineId AND h.Status <> 'CANCELLED'
WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = h.ComponentDemandId);
