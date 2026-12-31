/* READ-ONLY: một câu SELECT, chạy trong FVN_PCTP sau khi áp 450 và đồng bộ. */
SELECT p.PlanNo, pl.ProductionPlanLineId, ISNULL(pl.ProductionDate, p.PlanDate) AS PlanDate, h.Status AS DemandStatus,
       dl.ComponentPartNo, dl.SupplyMode, dl.SourceAreaCode, dl.RequiredQty, dl.NetRequiredQty, dl.IssuedQty,
       dl.NetRequiredQty - dl.IssuedQty AS OutstandingQty, dl.PartAvailableQty, t.PolicyState,
       (SELECT COUNT(*) FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = h.ComponentDemandId
          AND x.ComponentPartNo = dl.ComponentPartNo AND x.Disposition = 'NO_TRACK_LEAF') AS NoTrackLeafRows,
       (SELECT ISNULL(SUM(rl.RequestedQty - rl.IssuedQty), 0) FROM MES.FVN_ComponentRequestLine rl
          JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN ('REQUESTED','PARTIAL')
          WHERE rl.ComponentDemandLineId = dl.ComponentDemandLineId) AS OpenRequestQty,
       (SELECT COUNT(*) FROM MES.FVN_ProductionOrder o WHERE o.ProductionPlanLineId = pl.ProductionPlanLineId) AS ProductionOrderCount,
       CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '450') THEN 1 ELSE 0 END AS Has450
FROM MES.FVN_ProductionPlan p
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanId = p.ProductionPlanId
JOIN MES.FVN_ComponentDemandHeader h ON h.ProductionPlanLineId = pl.ProductionPlanLineId AND h.Status <> 'CANCELLED'
JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
LEFT JOIN MES.vw_FVN_ComponentDemandLineTrackingPolicy t ON t.ComponentDemandLineId = dl.ComponentDemandLineId
WHERE h.SiteCode = N'VN2W' AND p.PlanNo = N'020127FACE_ASSY' AND dl.ComponentPartNo = N'22110-K0R-V001-SEAL';
