/*
  Read-only diagnosis for a FIRM plan whose Control Tower shows no component demand.
  Target defaults: 021226FACE_ASSY / VN2W / product 22010-K1Y-J110.
  Run in the intended QA database. This script issues SELECT statements only.
  It does not invoke generators, refresh procedures, or modify data.
*/
SET NOCOUNT ON;

DECLARE @SiteCode nvarchar(30) = N'VN2W';
DECLARE @PlanNo nvarchar(80) = N'021226FACE_ASSY';
DECLARE @ProductPartNo nvarchar(100) = NULL; -- optionally set N'22010-K1Y-J110' to isolate this product

IF OBJECT_ID(N'MES.FVN_ProductionPlan', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionPlanLine', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentDemandHeader', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentDemandLine', N'U') IS NULL
BEGIN
    SELECT N'BLOCKED_SCHEMA' AS Diagnosis,
           N'Required plan/demand table is missing; inspect migration/object deployment before data diagnosis.' AS Detail;
    RETURN;
END;

CREATE TABLE #PlanLineSource
(
    ProductionPlanLineId bigint NOT NULL PRIMARY KEY,
    ProductPartSource varchar(8) NULL,
    SourceSchemaCheck nvarchar(30) NOT NULL
);
IF COL_LENGTH(N'MES.FVN_ProductionPlanLine', N'ProductPartSource') IS NOT NULL
BEGIN
    EXEC sys.sp_executesql
        N'INSERT #PlanLineSource(ProductionPlanLineId, ProductPartSource, SourceSchemaCheck)
          SELECT l.ProductionPlanLineId, l.ProductPartSource, N''COLUMN_PRESENT''
          FROM MES.FVN_ProductionPlan p
          JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
          WHERE p.PlanNo=@PlanNo AND p.SiteCode=@SiteCode
            AND (@ProductPartNo IS NULL OR l.ProductPartNo=@ProductPartNo);',
        N'@PlanNo nvarchar(80), @SiteCode nvarchar(30), @ProductPartNo nvarchar(100)',
        @PlanNo=@PlanNo, @SiteCode=@SiteCode, @ProductPartNo=@ProductPartNo;
END;
ELSE
BEGIN
    INSERT #PlanLineSource(ProductionPlanLineId, ProductPartSource, SourceSchemaCheck)
    SELECT l.ProductionPlanLineId, NULL, N'COLUMN_MISSING'
    FROM MES.FVN_ProductionPlan p
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId=p.ProductionPlanId
    WHERE p.PlanNo=@PlanNo AND p.SiteCode=@SiteCode
      AND (@ProductPartNo IS NULL OR l.ProductPartNo=@ProductPartNo);
END;

/* Result 1: target plan lines, source, date and effective IFS BOM alternative count. */
;WITH Target AS
(
    SELECT p.ProductionPlanId, p.PlanNo, p.SiteCode AS PlanSiteCode,
           p.Status AS PlanStatus, p.WorkflowStatusCode,
           p.PlanDate, l.ProductionPlanLineId, l.SiteCode AS LineSiteCode,
           l.LineNo, l.ProductPartNo, src.ProductPartSource, src.SourceSchemaCheck, l.PlannedQty, l.UomCode,
           ISNULL(l.ProductionDate, p.PlanDate) AS EffectivePlanDate
    FROM MES.FVN_ProductionPlan p
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId = p.ProductionPlanId
    JOIN #PlanLineSource src ON src.ProductionPlanLineId=l.ProductionPlanLineId
    WHERE p.PlanNo = @PlanNo
      AND p.SiteCode = @SiteCode
      AND (@ProductPartNo IS NULL OR l.ProductPartNo = @ProductPartNo)
)
SELECT t.*,
       bom.EffectiveAlternativeCount,
       ISNULL(bom.EffectiveComponentCount, 0) AS EffectiveComponentCount,
       ISNULL(bom.InventoryMappedComponentCount, 0) AS InventoryMappedComponentCount,
       CASE WHEN t.PlanSiteCode <> t.LineSiteCode THEN N'PLAN_LINE_SITE_MISMATCH'
            WHEN t.SourceSchemaCheck = N'COLUMN_MISSING' THEN N'PRODUCT_PART_SOURCE_COLUMN_MISSING_SCHEMA_DRIFT'
            WHEN ISNULL(t.ProductPartSource, N'IFS') = N'MANUAL' THEN N'MANUAL_SOURCE_NO_COMMON_IFS_DEMAND'
            WHEN bom.EffectiveAlternativeCount = 0 THEN N'NO_EFFECTIVE_BOM'
            WHEN bom.EffectiveAlternativeCount > 1 THEN N'AMBIGUOUS_EFFECTIVE_BOM'
            WHEN ISNULL(bom.EffectiveComponentCount, 0) = 0 THEN N'BOM_HAS_NO_EFFECTIVE_COMPONENT_ROWS'
            ELSE N'IFS_BOM_CANDIDATE_PRESENT' END AS BomSourceCheck
FROM Target t
OUTER APPLY
(
    SELECT COUNT(*) AS EffectiveAlternativeCount,
           SUM(ISNULL(c.ComponentCount, 0)) AS EffectiveComponentCount,
           SUM(ISNULL(c.InventoryMappedComponentCount, 0)) AS InventoryMappedComponentCount
    FROM IFS.FVN_BomHeader h
    JOIN IFS.FVN_BomAlternative a
      ON a.SiteCode = h.SiteCode AND a.PartNo = h.PartNo
     AND a.EngChgLevel = h.EngChgLevel AND a.BomTypeDb = h.BomTypeDb
    OUTER APPLY
    (
        SELECT COUNT(*) AS ComponentCount,
               SUM(CASE WHEN ip.PartNo IS NOT NULL THEN 1 ELSE 0 END) AS InventoryMappedComponentCount
        FROM IFS.FVN_BomComponent bc
        LEFT JOIN IFS.FVN_InventoryPart ip
          ON ip.SiteCode = bc.ComponentContract AND ip.PartNo = bc.ComponentPartNo
        WHERE bc.SiteCode = h.SiteCode AND bc.PartNo = h.PartNo
          AND bc.EngChgLevel = h.EngChgLevel AND bc.BomTypeDb = h.BomTypeDb
          AND bc.AlternativeNo = a.AlternativeNo
          AND bc.EffectiveInDate <= CAST(t.EffectivePlanDate AS datetime2(0))
          AND (bc.EffectiveOutDate IS NULL OR bc.EffectiveOutDate >= CAST(t.EffectivePlanDate AS datetime2(0)))
          AND bc.QtyPerAssembly > 0
    ) c
    WHERE h.SiteCode = t.LineSiteCode
      AND h.PartNo = t.ProductPartNo
      AND h.EffectiveInDate <= CAST(t.EffectivePlanDate AS datetime2(0))
      AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= CAST(t.EffectivePlanDate AS datetime2(0)))
) bom
ORDER BY t.LineNo, t.ProductionPlanLineId;

/* Result 2: demand header for target lines, including cross-Site and empty-header cases. */
;WITH Target AS
(
    SELECT p.PlanNo, p.SiteCode AS PlanSiteCode, p.Status AS PlanStatus,
           l.ProductionPlanLineId, l.SiteCode AS LineSiteCode, l.ProductPartNo,
           src.ProductPartSource, src.SourceSchemaCheck, l.LineNo
    FROM MES.FVN_ProductionPlan p
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId = p.ProductionPlanId
    JOIN #PlanLineSource src ON src.ProductionPlanLineId=l.ProductionPlanLineId
    WHERE p.PlanNo = @PlanNo AND p.SiteCode = @SiteCode
      AND (@ProductPartNo IS NULL OR l.ProductPartNo = @ProductPartNo)
)
SELECT t.PlanNo, t.PlanSiteCode, t.PlanStatus, t.LineNo, t.ProductionPlanLineId,
       t.LineSiteCode, t.ProductPartNo, t.ProductPartSource,
       h.ComponentDemandId, h.SiteCode AS DemandSiteCode, h.ProductionPlanLineId AS DemandPlanLineId,
       h.ProductPartNo AS DemandProductPartNo, h.Status AS DemandStatus,
       COUNT_BIG(dl.ComponentDemandLineId) AS DemandLineCount,
       CASE WHEN h.ComponentDemandId IS NULL THEN N'NO_HEADER_FOR_PLANLINE'
            WHEN h.SiteCode <> t.LineSiteCode THEN N'DEMAND_SITE_MISMATCH'
            WHEN COUNT_BIG(dl.ComponentDemandLineId) = 0 THEN N'HEADER_WITHOUT_LINES'
            ELSE N'HEADER_AND_LINES_PRESENT' END AS DemandCheck
FROM Target t
LEFT JOIN MES.FVN_ComponentDemandHeader h
  ON h.ProductionPlanLineId = t.ProductionPlanLineId
LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
GROUP BY t.PlanNo, t.PlanSiteCode, t.PlanStatus, t.LineNo, t.ProductionPlanLineId,
         t.LineSiteCode, t.ProductPartNo, t.ProductPartSource,
         h.ComponentDemandId, h.SiteCode, h.ProductionPlanLineId, h.ProductPartNo, h.Status
ORDER BY t.LineNo, t.ProductionPlanLineId, h.ComponentDemandId;

/* Result 3: SQL equivalent of Dashboard demand APPLY and ListV2 line query.
   A live, non-cancelled header with >=1 line should be visible in the dashboard and detail list. */
;WITH Target AS
(
    SELECT p.ProductionPlanId, p.PlanNo, p.SiteCode AS PlanSiteCode, p.Status AS PlanStatus,
           l.ProductionPlanLineId, l.SiteCode AS LineSiteCode, l.ProductPartNo, l.LineNo
    FROM MES.FVN_ProductionPlan p
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId = p.ProductionPlanId
    WHERE p.PlanNo = @PlanNo AND p.SiteCode = @SiteCode
      AND (@ProductPartNo IS NULL OR l.ProductPartNo = @ProductPartNo)
)
SELECT t.PlanNo, t.PlanSiteCode, t.LineNo, t.ProductionPlanLineId, t.ProductPartNo,
       h.ComponentDemandId, h.SiteCode AS DemandSiteCode, h.Status AS DemandStatus,
       dl.ComponentDemandLineId, dl.SiteCode AS DemandLineSiteCode, dl.ComponentPartNo,
       CASE WHEN h.ComponentDemandId IS NULL THEN N'CONTROL_TOWER_EXPECTS_EMPTY'
            WHEN h.Status = N'CANCELLED' THEN N'CONTROL_TOWER_FILTERS_CANCELLED'
            WHEN dl.ComponentDemandLineId IS NULL THEN N'DASHBOARD_HEADER_PRESENT_BUT_DETAIL_LIST_EMPTY'
            ELSE N'CONTROL_TOWER_AND_LISTV2_SHOULD_RETURN_ROW' END AS ReadPathCheck
FROM Target t
LEFT JOIN MES.FVN_ComponentDemandHeader h ON h.ProductionPlanLineId = t.ProductionPlanLineId
LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
ORDER BY t.LineNo, h.ComponentDemandId, dl.ComponentDemandLineId;

/* Result 4: candidate demand on the same product/site but attached to a different plan line.
   This identifies likely bad PlanLineId linkage without modifying or guessing a correction. */
;WITH Target AS
(
    SELECT p.ProductionPlanId, p.PlanNo, p.SiteCode, l.ProductionPlanLineId,
           l.ProductPartNo, l.LineNo
    FROM MES.FVN_ProductionPlan p
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanId = p.ProductionPlanId
    WHERE p.PlanNo = @PlanNo AND p.SiteCode = @SiteCode
      AND (@ProductPartNo IS NULL OR l.ProductPartNo = @ProductPartNo)
)
SELECT t.PlanNo, t.ProductionPlanLineId AS ExpectedPlanLineId, t.ProductPartNo,
       h.ComponentDemandId, h.ProductionPlanLineId AS ActualPlanLineId,
       h.SiteCode AS DemandSiteCode, hp.PlanNo AS ActualPlanNo, hp.SiteCode AS ActualPlanSiteCode,
       h.ProductPartNo AS DemandProductPartNo, h.Status AS DemandStatus
FROM Target t
JOIN MES.FVN_ComponentDemandHeader h
  ON h.SiteCode = t.SiteCode AND h.ProductPartNo = t.ProductPartNo
LEFT JOIN MES.FVN_ProductionPlanLine hl ON hl.ProductionPlanLineId = h.ProductionPlanLineId
LEFT JOIN MES.FVN_ProductionPlan hp ON hp.ProductionPlanId = hl.ProductionPlanId
WHERE h.ProductionPlanLineId <> t.ProductionPlanLineId
ORDER BY t.LineNo, h.ComponentDemandId;

/* Result 5: relevant installed object definitions, read-only deployment evidence. */
SELECT s.name AS SchemaName, o.name AS ObjectName, o.type_desc AS ObjectType,
       OBJECT_DEFINITION(o.object_id) AS SqlDefinition
FROM sys.objects o
JOIN sys.schemas s ON s.schema_id = o.schema_id
WHERE (s.name = N'MES' AND o.name IN
       (N'usp_FVN_ProductionPlan_Firm', N'tr_FVN_ProductionPlan_GenerateComponentDemand',
        N'usp_FVN_GenerateComponentDemandV2', N'usp_FVN_GenerateComponentDemand',
        N'usp_FVN_ProductionFlow_Dashboard', N'usp_FVN_ComponentDemand_ListV2'))
ORDER BY o.name;

/* Result 6: migration ledger + enabled state of the FIRM generator trigger. */
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NOT NULL
BEGIN
    EXEC(N'SELECT MigrationVersion, MigrationName
          FROM MES.FVN_SchemaMigration
          WHERE MigrationVersion IN (''033'', ''034'', ''036'', ''038'', ''047'', ''049'', ''096'',
                                     ''181'', ''184'', ''189'', ''190'', ''194'', ''337'', ''402'', ''403'', ''404'')
          ORDER BY TRY_CONVERT(int, MigrationVersion), MigrationVersion;');
END;
ELSE
    SELECT N'MISSING_MIGRATION_LEDGER' AS MigrationLedgerStatus;

SELECT t.name AS TriggerName, t.is_disabled,
       OBJECT_DEFINITION(t.object_id) AS TriggerDefinition
FROM sys.triggers t
WHERE t.parent_id = OBJECT_ID(N'MES.FVN_ProductionPlan')
  AND t.name = N'tr_FVN_ProductionPlan_GenerateComponentDemand';

SELECT c.name AS ColumnName, ty.name AS SqlType, c.max_length, c.is_nullable,
       dc.name AS DefaultConstraint, dc.definition AS DefaultDefinition,
       cc.name AS CheckConstraint, cc.definition AS CheckDefinition
FROM sys.columns c
JOIN sys.types ty ON ty.user_type_id = c.user_type_id
LEFT JOIN sys.default_constraints dc
  ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
LEFT JOIN sys.check_constraints cc ON cc.parent_object_id = c.object_id
WHERE c.object_id = OBJECT_ID(N'MES.FVN_ProductionPlanLine')
  AND c.name = N'ProductPartSource';

/* Interpretation:
   - (i) no headers in Result 2 for all target lines + no candidate in Result 4:
     demand was not persisted. If FIRM is set, inspect whether migration 181's procedure/trigger
     was installed and whether FIRM was performed through the supported transition path.
   - (ii) Result 2 reports a Site mismatch, or Result 4 shows a same-product/site demand on a
     different line: persisted demand linkage/data is inconsistent; preserve rows for DBA review.
   - (iii) Result 3 says CONTROL_TOWER_AND_LISTV2_SHOULD_RETURN_ROW while UI is empty:
     compare the actual dashboard result (date/dept scope) and service's Site/PlanLine inputs;
     this points to UI/read-path filtering or stale state, not BOM generation.
   - MANUAL source deliberately returns an empty common IFS demand grid in ProductionFlowRepository.
   - BOM and component counts use Site + product + plan effective date. Migration 189 uses a LEFT JOIN
     to inventory master for level-one BOM components; InventoryMappedComponentCount is diagnostic
     context and does not itself mean the recursive generator would omit that row.
*/
