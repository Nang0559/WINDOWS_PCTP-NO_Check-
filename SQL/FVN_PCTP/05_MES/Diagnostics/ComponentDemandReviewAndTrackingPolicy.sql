/*
 Diagnostic: Component demand review gate and TRACKED/VIRTUAL policy.
 Read-only. Run in FVN_PCTP after migration 187.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58790,'Run this diagnostic only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='187')
 THROW 58791,'Migration 187 has not been applied.',1;

PRINT '1. FIRM plan lines, generated demand, review cycles and submitted requests';
SELECT p.SiteCode,p.PlanNo,pl.ProductionPlanLineId,pl.ProductPartNo,pl.PlannedQty,
       p.Status PlanStatus,h.ComponentDemandId,h.Status DemandStatus,
       rv.ReviewNo,rv.Status ReviewStatus,rv.ReviewedBy,rv.SubmittedBy,rv.SubmittedAtUtc,
       rq.RequestNo,rq.Status RequestStatus,rq.RequestedBy,rq.RequestedAtUtc
FROM MES.FVN_ProductionPlanLine pl
JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=pl.ProductionPlanId
LEFT JOIN MES.FVN_ComponentDemandHeader h ON h.ProductionPlanLineId=pl.ProductionPlanLineId
LEFT JOIN MES.FVN_ComponentDemandReview rv ON rv.ComponentDemandId=h.ComponentDemandId
LEFT JOIN MES.FVN_ComponentRequest rq ON rq.ComponentDemandId=h.ComponentDemandId
WHERE p.Status='FIRM' OR p.WorkflowStatusCode=20
ORDER BY p.SiteCode,p.PlanNo,pl.ProductionPlanLineId,rv.ReviewNo,rq.RequestedAtUtc;

PRINT '2. Outstanding review quantities and reasons';
SELECT dh.SiteCode,dh.ProductionPlanLineId,r.ComponentDemandReviewId,r.ReviewNo,r.Status,
       l.ComponentPartNo,l.RequiredQtyAtReview,l.WipAvailableQtyAtReview,
       l.OutstandingQtyAtReview,l.ApprovedQty,l.SubmittedQty,l.AdjustmentReason
FROM MES.FVN_ComponentDemandReview r
JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=r.ComponentDemandId
JOIN MES.FVN_ComponentDemandReviewLine l ON l.ComponentDemandReviewId=r.ComponentDemandReviewId
ORDER BY r.CreatedAtUtc DESC,l.ComponentPartNo;

PRINT '3. Review audit history';
SELECT a.ReviewAuditId,a.ComponentDemandReviewId,a.ComponentDemandReviewLineId,
       a.ActionCode,a.OldQty,a.NewQty,a.Reason,a.ActorCode,a.ActionAtUtc
FROM MES.FVN_ComponentDemandReviewAudit a
ORDER BY a.ActionAtUtc DESC,a.ReviewAuditId DESC;

PRINT '4. Effective tracking policies configured';
SELECT p.TrackingPolicyId,p.SiteCode,p.ProductionLineCode,p.OperationNo,p.PartNo,
       p.TrackingMode,p.EffectiveFrom,p.EffectiveTo,p.IsActive,p.Reason,p.UpdatedBy,p.UpdatedAtUtc
FROM MES.FVN_ProductionPartTrackingPolicy p
ORDER BY p.SiteCode,p.PartNo,p.ProductionLineCode,p.OperationNo,p.EffectiveFrom DESC;

PRINT '5. Confirm direct request creation is blocked';
SELECT OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create',N'P')) AS DirectCreateProcedureDefinition;
GO
