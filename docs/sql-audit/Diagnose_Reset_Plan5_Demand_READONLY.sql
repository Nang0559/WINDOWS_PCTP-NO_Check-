/*
  QA/test-only, read-only post-reset check for Plan 5 / VN2W / lines 29-42.
  Does not call FIRM, demand generation, HU, label or reset procedures.
*/
SET NOCOUNT ON;
DECLARE @SiteCode nvarchar(30)=N'VN2W';
DECLARE @PlanNo nvarchar(80)=N'021226FACE_ASSY';

/* 1. Plan lines and persisted demand after reset/re-import. */
;WITH Demand AS
(
    SELECT h.ProductionPlanLineId,COUNT_BIG(*) AS DemandHeaderCount,
           SUM(CASE WHEN h.SiteCode<>l.SiteCode THEN 1 ELSE 0 END) AS WrongSiteHeaderCount,
           SUM(CASE WHEN h.ProductPartNo<>l.ProductPartNo THEN 1 ELSE 0 END) AS WrongProductHeaderCount,
           SUM(ISNULL(x.DemandLineCount,0)) AS DemandLineCount,
           MIN(h.CreatedAtUtc) AS FirstDemandCreatedAtUtc,
           MAX(h.CreatedAtUtc) AS LastDemandCreatedAtUtc
    FROM MES.FVN_ComponentDemandHeader h
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId=h.ProductionPlanLineId
    OUTER APPLY
    (
        SELECT COUNT_BIG(*) AS DemandLineCount
        FROM MES.FVN_ComponentDemandLine dl WHERE dl.ComponentDemandId=h.ComponentDemandId
    ) x
    GROUP BY h.ProductionPlanLineId
)
SELECT p.PlanNo,p.ProductionPlanId,p.SiteCode AS PlanSiteCode,p.Status,p.WorkflowStatusCode,p.CreatedAtUtc,
       l.ProductionPlanLineId,l.[LineNo],l.SiteCode AS LineSiteCode,l.ProductPartNo,l.ProductPartSource,
       l.PlannedQty,l.UomCode,ISNULL(l.ProductionDate,p.PlanDate) AS GeneratorAsOfDate,
       ISNULL(d.DemandHeaderCount,0) AS DemandHeaderCount,
       ISNULL(d.DemandLineCount,0) AS DemandLineCount,
       d.FirstDemandCreatedAtUtc,d.LastDemandCreatedAtUtc,
       CASE WHEN p.SiteCode<>l.SiteCode THEN N'PLAN_LINE_SITE_MISMATCH'
            WHEN l.ProductPartSource=N'MANUAL' THEN N'MANUAL_PATH_EXPECTED'
            WHEN ISNULL(d.DemandHeaderCount,0)=0 THEN N'NO_HEADER'
            WHEN ISNULL(d.WrongSiteHeaderCount,0)>0 OR ISNULL(d.WrongProductHeaderCount,0)>0 THEN N'HEADER_METADATA_MISMATCH'
            WHEN ISNULL(d.DemandLineCount,0)=0 THEN N'HEADER_WITHOUT_LINES'
            ELSE N'DEMAND_PRESENT' END AS CheckResult
FROM MES.FVN_ProductionPlan p
JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
LEFT JOIN Demand d ON d.ProductionPlanLineId=l.ProductionPlanLineId
WHERE p.PlanNo=@PlanNo AND p.SiteCode=@SiteCode
  AND l.ProductionPlanLineId BETWEEN 29 AND 42
ORDER BY l.[LineNo],l.ProductionPlanLineId;

/* 2. All BOM candidates for each Plan 5 line, including expired/future alternatives.
   Date/revision predicates here mirror migration 189's effective-BOM function and generator. */
SELECT p.PlanNo,l.ProductionPlanLineId,l.[LineNo],l.SiteCode,l.ProductPartNo,l.ProductPartSource,
       ISNULL(l.ProductionDate,p.PlanDate) AS GeneratorAsOfDate,
       h.EngChgLevel,h.EngRevision,h.EngChgOrder,h.BomTypeDb,a.AlternativeNo,
       h.EffectiveInDate AS HeaderEffectiveInDate,h.EffectiveOutDate AS HeaderEffectiveOutDate,
       CONVERT(bit,CASE WHEN h.EffectiveInDate<=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0))
                         AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0)))
                        THEN 1 ELSE 0 END) AS HeaderEffectiveAtPlanDate,
       parts.EffectiveComponentCount,parts.InventoryMappedComponentCount,
       parts.ComponentEffectiveInMin,parts.ComponentEffectiveOutMax
FROM MES.FVN_ProductionPlan p
JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
LEFT JOIN IFS.FVN_BomHeader h ON h.SiteCode=l.SiteCode AND h.PartNo=l.ProductPartNo
LEFT JOIN IFS.FVN_BomAlternative a
  ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
 AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
OUTER APPLY
(
    SELECT COUNT_BIG(*) AS EffectiveComponentCount,
           SUM(CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END) AS InventoryMappedComponentCount,
           MIN(c.EffectiveInDate) AS ComponentEffectiveInMin,
           MAX(c.EffectiveOutDate) AS ComponentEffectiveOutMax
    FROM IFS.FVN_BomComponent c
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.ComponentContract AND ip.PartNo=c.ComponentPartNo
    WHERE c.SiteCode=h.SiteCode AND c.PartNo=h.PartNo
      AND c.EngChgLevel=h.EngChgLevel AND c.BomTypeDb=h.BomTypeDb AND c.AlternativeNo=a.AlternativeNo
      AND c.EffectiveInDate<=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0))
      AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=CAST(ISNULL(l.ProductionDate,p.PlanDate) AS datetime2(0)))
      AND c.QtyPerAssembly>0
) parts
WHERE p.PlanNo=@PlanNo AND p.SiteCode=@SiteCode
  AND l.ProductionPlanLineId BETWEEN 29 AND 42
ORDER BY l.[LineNo],h.EngChgLevel,h.BomTypeDb,a.AlternativeNo;

/* 3. Successful plan workflow events and live definitions; failed generator errors are not persisted
   in FVN_ProductionWorkflowEvent because the FIRM transaction rolls back. */
SELECT p.PlanNo,p.ProductionPlanId,e.WorkflowEventId,e.OccurredAtUtc,e.ActionName,
       e.FromStatus,e.ToStatus,e.ActorCode,e.Reason,e.CorrelationId
FROM MES.FVN_ProductionPlan p
LEFT JOIN MES.FVN_ProductionWorkflowEvent e ON e.EntityType='PLAN' AND e.EntityId=p.ProductionPlanId
WHERE p.PlanNo=@PlanNo AND p.SiteCode=@SiteCode
ORDER BY e.OccurredAtUtc,e.WorkflowEventId;

SELECT s.name AS SchemaName,o.name AS ObjectName,o.type_desc,OBJECT_DEFINITION(o.object_id) AS SqlDefinition
FROM sys.objects o JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE s.name=N'MES' AND o.name IN
 (N'usp_FVN_ProductionPlan_Firm',N'usp_FVN_GenerateComponentDemandV2',N'usp_FVN_GenerateComponentDemand',
  N'fn_FVN_EffectiveBomAlternatives',N'tr_FVN_ProductionPlan_GenerateComponentDemand')
ORDER BY o.name;

/* 4. Reset allowlist audit from the repository reset script, compared with existing objects.
   CONFIG_KEPT = explicitly in #KeepTables; RESET_DATA = explicitly in #ResetTables;
   NOT_CLASSIFIED = neither (the reset script should fail closed if such a table has rows). */
;WITH LabelConfig AS
(
    SELECT * FROM (VALUES
      (N'MES',N'FVN_ProductionPartPolicy',N'CONFIG_KEPT'),
      (N'MES',N'FVN_ProductionLabelProfile',N'CONFIG_KEPT'),
      (N'MES',N'FVN_ProductionPackSpec',N'CONFIG_KEPT'),
      (N'MES',N'FVN_ComponentPackSpec',N'CONFIG_KEPT'),
      (N'MES',N'FVN_HandlingUnitFeatureFlag',N'CONFIG_KEPT'),
      (N'MES',N'FVN_HandlingUnitLifecycleTransition',N'CONFIG_KEPT'),
      (N'MES',N'FVN_ProductionOutputDestinationRule',N'CONFIG_KEPT'),
      (N'MES',N'FVN_HuLabelTemplate',N'NOT_CLASSIFIED'),
      (N'MES',N'FVN_LabelIdentity',N'NOT_CLASSIFIED'),
      (N'MES',N'FVN_ProductionPlan',N'RESET_DATA'),
      (N'MES',N'FVN_ProductionPlanLine',N'RESET_DATA'),
      (N'MES',N'FVN_ComponentDemandHeader',N'RESET_DATA'),
      (N'MES',N'FVN_ComponentDemandLine',N'RESET_DATA'),
      (N'MES',N'FVN_HandlingUnit',N'RESET_DATA'),
      (N'MES',N'FVN_HandlingUnitContent',N'RESET_DATA')
    ) v(SchemaName,TableName,ResetClassification)
)
SELECT c.SchemaName,c.TableName,c.ResetClassification,
       CASE WHEN t.object_id IS NULL THEN N'OBJECT_MISSING' ELSE N'OBJECT_PRESENT' END AS ObjectState,
       CASE WHEN t.object_id IS NULL THEN NULL
            ELSE (SELECT SUM(CONVERT(bigint,ps.rows)) FROM sys.partitions ps
                  WHERE ps.object_id=t.object_id AND ps.index_id IN(0,1)) END AS ApproxRows
FROM LabelConfig c
LEFT JOIN sys.schemas s ON s.name=c.SchemaName
LEFT JOIN sys.tables t ON t.schema_id=s.schema_id AND t.name=c.TableName
ORDER BY c.ResetClassification,c.TableName;
