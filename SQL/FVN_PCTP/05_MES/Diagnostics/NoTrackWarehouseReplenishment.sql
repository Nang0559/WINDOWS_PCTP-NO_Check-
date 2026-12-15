/*
 Read-only diagnostic for migration 188.
 Confirms effective policy selection and TRACKED fallback.
 Does not create stock, issue material, or change policy.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58890,'Run in FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='188')
 THROW 58891,'Migration 188 is not recorded.',1;

PRINT '1. Policy catalogue including inactive/history rows';
SELECT TrackingPolicyId,SiteCode,ProductionLineCode,OperationNo,PartNo,
       TrackingMode,EffectiveFrom,EffectiveTo,IsActive,Reason,UpdatedBy,UpdatedAtUtc
FROM MES.FVN_ProductionPartTrackingPolicy
ORDER BY SiteCode,PartNo,ProductionLineCode,OperationNo,EffectiveFrom DESC;

PRINT '2. Effective mode for each current policy row; no policy should resolve to TRACKED';
SELECT p.TrackingPolicyId,p.SiteCode,p.ProductionLineCode,p.OperationNo,p.PartNo,
       x.TrackingMode EffectiveMode,x.IsExplicit,x.TrackingPolicyId EffectivePolicyId
FROM MES.FVN_ProductionPartTrackingPolicy p
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode
 (p.SiteCode,p.ProductionLineCode,p.OperationNo,p.PartNo,CONVERT(date,SYSUTCDATETIME())) x
WHERE p.IsActive=1
ORDER BY p.SiteCode,p.PartNo,p.ProductionLineCode,p.OperationNo;

PRINT '3. Production request lines that would violate NO_TRACK';
SELECT r.RequestNo,r.Status,dh.SiteCode,dh.ProductionPlanLineId,
       pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,rl.RequestedQty,
       pm.TrackingMode
FROM MES.FVN_ComponentRequestLine rl
JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId=rl.ComponentRequestId
JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode
 (dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) pm
WHERE pm.TrackingMode='NO_TRACK';

PRINT '4. Guard definition';
SELECT OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack',N'TR')) TriggerDefinition;
GO
