/*
 Stocktake policy review (read-only). Run on FVN_PCTP before go-live and after changing a policy.
 The built-in default is strict: ReasonRequiredAbovePct=0 (every non-zero variance needs a reason before approval), RecountThresholdPct=2,
 recount by a different person, RequireFreeze=1, ExemptAddedLines=0 (a line added outside the snapshot has expected 0 so it is 100% off and must be recounted).
 Decide the thresholds per Site / Area with the warehouse owners, then set them with MES.usp_FVN_Stocktake_SetPolicy (needs WAREHOUSE.STOCKTAKE_POLICY).
 SetPolicy overwrites every parameter you pass: send the full set you want, e.g.
   EXEC MES.usp_FVN_Stocktake_SetPolicy @SiteCode=N'VN2W',@AreaCode='PART',@ActorCode=N'<admin>',
        @RecountThresholdPct=2,@RecountThresholdQty=NULL,@ReasonRequiredAbovePct=0.5,
        @RequireFreeze=1,@RecountByDifferentPerson=1,@EnforceSqlPermission=1,@ExemptAddedLines=0;
 Thresholds are "exceeds" (>) for both the percentage and the quantity (migration 208).
*/
SET NOCOUNT ON;
SELECT s.SiteCode,a.AreaCode,
       p.RecountThresholdPct,p.RecountThresholdQty,p.ReasonRequiredAbovePct,p.RequireFreeze,p.RecountByDifferentPerson,p.EnforceSqlPermission,p.ExemptAddedLines,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_StocktakePolicy x WHERE x.SiteCode=s.SiteCode AND x.AreaCode=a.AreaCode) THEN N'Area policy'
            WHEN EXISTS(SELECT 1 FROM MES.FVN_StocktakePolicy x WHERE x.SiteCode=s.SiteCode AND x.AreaCode='*') THEN N'Site policy (*)'
            ELSE N'BUILT-IN DEFAULT (strict) - review' END AS Source
FROM (SELECT DISTINCT SiteCode FROM MES.FVN_StocktakeHeader) s
CROSS JOIN (VALUES('PART'),('WIP'),('FG')) a(AreaCode)
CROSS APPLY MES.fn_FVN_StocktakePolicy(s.SiteCode,a.AreaCode) p
ORDER BY s.SiteCode,a.AreaCode;

-- Open stocktakes that would still be blocked by the strict defaults (lines needing recount / a reason right now).
SELECT h.StocktakeNo,h.SiteCode,h.AreaCode,h.Status,
       SUM(CASE WHEN c.RecountRequired=1 THEN 1 ELSE 0 END) AS RecountLines,
       SUM(CASE WHEN c.ReasonMissing=1 THEN 1 ELSE 0 END) AS ReasonMissingLines,
       SUM(CASE WHEN l.IsUnexpected=1 THEN 1 ELSE 0 END) AS AddedLines
FROM MES.FVN_StocktakeHeader h
JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId
WHERE h.Status IN('COUNTING','REJECTED','SUBMITTED')
GROUP BY h.StocktakeNo,h.SiteCode,h.AreaCode,h.Status;
