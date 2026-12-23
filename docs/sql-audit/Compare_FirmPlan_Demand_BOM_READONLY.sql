/*
  Read-only side-by-side diagnosis: known-good Plan 4 vs missing-demand Plan 5.
  Run against QA/test FVN_PCTP only. No procedures are executed and no rows are changed.
*/
SET NOCOUNT ON;
DECLARE @SiteCode nvarchar(30)=N'VN2W';
DECLARE @Plan4 nvarchar(80)=N'031126FACE_ASSY';
DECLARE @Plan5 nvarchar(80)=N'021226FACE_ASSY';

/* Result 1: every line and the Demand header/line counts as stored. */
SELECT CASE WHEN p.PlanNo=@Plan4 THEN N'PLAN4_CONTROL' ELSE N'PLAN5_MISSING' END AS ComparisonSide,
       p.PlanNo,p.ProductionPlanId,p.SiteCode AS PlanSiteCode,p.Status,p.WorkflowStatusCode,
       p.CreatedAtUtc,p.PlanDate,l.ProductionPlanLineId,l.LineNo,l.SiteCode AS LineSiteCode,
       l.ProductPartNo,l.ProductPartSource,l.PlannedQty,l.UomCode,
       ISNULL(l.ProductionDate,p.PlanDate) AS GeneratorAsOfDate,
       h.ComponentDemandId,h.SiteCode AS DemandSiteCode,h.ProductPartNo AS DemandProductPartNo,
       h.BomEngChgLevel,h.BomTypeDb,h.AlternativeNo,h.Status AS DemandStatus,
       COUNT_BIG(dl.ComponentDemandLineId) AS DemandLineCount,
       MIN(h.CreatedAtUtc) AS DemandCreatedAtUtc,
       CASE WHEN h.ComponentDemandId IS NULL THEN N'NO_DEMAND_HEADER'
            WHEN h.SiteCode<>l.SiteCode THEN N'DEMAND_SITE_MISMATCH'
            WHEN h.ProductPartNo<>l.ProductPartNo THEN N'DEMAND_PRODUCT_MISMATCH'
            WHEN COUNT_BIG(dl.ComponentDemandLineId)=0 THEN N'HEADER_WITHOUT_DETAIL'
            ELSE N'DEMAND_PRESENT' END AS DemandCheck
FROM MES.FVN_ProductionPlan p
JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
LEFT JOIN MES.FVN_ComponentDemandHeader h ON h.ProductionPlanLineId=l.ProductionPlanLineId
LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId=h.ComponentDemandId
WHERE p.SiteCode=@SiteCode AND p.PlanNo IN(@Plan4,@Plan5)
GROUP BY p.PlanNo,p.ProductionPlanId,p.SiteCode,p.Status,p.WorkflowStatusCode,p.CreatedAtUtc,p.PlanDate,
         l.ProductionPlanLineId,l.LineNo,l.SiteCode,l.ProductPartNo,l.ProductPartSource,l.PlannedQty,l.UomCode,
         l.ProductionDate,h.ComponentDemandId,h.SiteCode,h.ProductPartNo,h.BomEngChgLevel,h.BomTypeDb,
         h.AlternativeNo,h.Status
ORDER BY p.PlanNo,l.LineNo,l.ProductionPlanLineId;

/* Result 2: BOM alternatives regardless of date, then date-match flag and effective component count.
   Function 189 selects on header Site+Part and header EffectiveInDate/EffectiveOutDate; it joins
   Alternative by Site+Part+EngChgLevel+BomTypeDb. It does not filter on EngRevision, EngChgOrder,
   phase-in/out, or component effective dates at the alternative-selection step. The generator then
   filters component rows by component EffectiveInDate/EffectiveOutDate at the same plan date.
*/
SELECT p.PlanNo,l.ProductionPlanLineId,l.LineNo,l.SiteCode,l.ProductPartNo,
       ISNULL(l.ProductionDate,p.PlanDate) AS GeneratorAsOfDate,
       h.EngChgLevel,h.BomTypeDb,h.EngRevision,h.EngChgOrder,a.AlternativeNo,
       h.EffectiveInDate AS HeaderEffectiveInDate,h.EffectiveOutDate AS HeaderEffectiveOutDate,
       CASE WHEN h.EffectiveInDate<=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0))
                  AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0)))
            THEN CONVERT(bit,1) ELSE CONVERT(bit,0) END AS HeaderEffectiveAtPlanDate,
       comp.EffectiveComponentCount,comp.InventoryMappedComponentCount,
       comp.FirstComponentEffectiveInDate,comp.LastComponentEffectiveOutDate
FROM MES.FVN_ProductionPlan p
JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
LEFT JOIN IFS.FVN_BomHeader h ON h.SiteCode=l.SiteCode AND h.PartNo=l.ProductPartNo
LEFT JOIN IFS.FVN_BomAlternative a
  ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
 AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
OUTER APPLY
(
    SELECT COUNT(*) AS EffectiveComponentCount,
           SUM(CASE WHEN ip.PartNo IS NOT NULL THEN 1 ELSE 0 END) AS InventoryMappedComponentCount,
           MIN(c.EffectiveInDate) AS FirstComponentEffectiveInDate,
           MAX(c.EffectiveOutDate) AS LastComponentEffectiveOutDate
    FROM IFS.FVN_BomComponent c
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.ComponentContract AND ip.PartNo=c.ComponentPartNo
    WHERE c.SiteCode=h.SiteCode AND c.PartNo=h.PartNo
      AND c.EngChgLevel=h.EngChgLevel AND c.BomTypeDb=h.BomTypeDb AND c.AlternativeNo=a.AlternativeNo
      AND c.EffectiveInDate<=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0))
      AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0)))
      AND c.QtyPerAssembly>0
) comp
WHERE p.SiteCode=@SiteCode AND p.PlanNo IN(@Plan4,@Plan5)
ORDER BY p.PlanNo,l.LineNo,h.EngChgLevel,h.BomTypeDb,a.AlternativeNo;

/* Result 3: successful workflow events only. SQL generator errors are thrown and rolled back;
   these events cannot prove a failed generator run unless application/SQL error logging exists elsewhere.
*/
SELECT p.PlanNo,p.ProductionPlanId,e.WorkflowEventId,e.OccurredAtUtc,e.ActionName,
       e.FromStatus,e.ToStatus,e.ActorCode,e.Reason,e.CorrelationId
FROM MES.FVN_ProductionPlan p
LEFT JOIN MES.FVN_ProductionWorkflowEvent e
  ON e.EntityType=N'PLAN' AND e.EntityId=p.ProductionPlanId
WHERE p.SiteCode=@SiteCode AND p.PlanNo IN(@Plan4,@Plan5)
ORDER BY p.PlanNo,e.OccurredAtUtc,e.WorkflowEventId;

/* Result 4: installed object signatures/definitions to compare with repository migrations. */
SELECT s.name AS SchemaName,o.name AS ObjectName,o.type_desc,OBJECT_DEFINITION(o.object_id) AS SqlDefinition
FROM sys.objects o JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE s.name=N'MES' AND o.name IN
 (N'usp_FVN_ProductionPlan_Firm',N'usp_FVN_GenerateComponentDemandV2',
  N'usp_FVN_GenerateComponentDemand',N'fn_FVN_EffectiveBomAlternatives',
  N'tr_FVN_ProductionPlan_GenerateComponentDemand')
ORDER BY o.name;

/* No migration-defined persistent error table for failed FIRM/generator executions was found in
   033/036/038/181/189/190/194. The workflow event is written only on a successful transition.
*/
