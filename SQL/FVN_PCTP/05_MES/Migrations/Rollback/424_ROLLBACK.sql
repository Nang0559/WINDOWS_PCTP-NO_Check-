/* Rollback 424: trả view về bản 382. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
ALTER VIEW MES.vw_FVN_LotPlanFreeHu
AS
SELECT CONVERT(varchar(12),'FG') AS Kind,b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.InternalLotNo AS LotNo,
       b.EffectiveQty AS AvailQty,b.MinCloseQty AS PackQty,
       MES.ufn_FVN_FgLotFifoKey(b.InternalLotNo) AS FifoKey,
       CONVERT(date,h.CreatedAtUtc) AS FifoDate,h.CreatedAtUtc
FROM MES.vw_FVN_FgCartonBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.IsFree=1 AND b.EffectiveQty>0
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlan p ON p.LotPlanId=s.LotPlanId
                 WHERE s.HandlingUnitId=b.HandlingUnitId AND p.PlanStatus IN('PLANNED','COMPLETE'))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus='LINKED' AND p.ResultQr=b.QrPayload)
UNION ALL
SELECT 'COMPONENT',b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.LotNo,
       b.PartNotIssuedQty,CONVERT(decimal(19,6),NULL),
       CONVERT(nvarchar(40),CONVERT(char(8),MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),112)+b.LotNo),
       MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),h.CreatedAtUtc
FROM MES.vw_FVN_HandlingUnitWipBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.CartonMaterialState IN('NOT_ISSUED','PART_AVAILABLE') AND b.PartNotIssuedQty>0
  AND h.HandlingUnitStatus NOT IN('OPEN','VOID','SHIPPED','RETIRED')
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlan p ON p.LotPlanId=s.LotPlanId
                 WHERE s.HandlingUnitId=b.HandlingUnitId AND p.PlanStatus IN('PLANNED','COMPLETE'))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus='LINKED' AND p.ResultQr=b.QrPayload);
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='424' AND MigrationName=N'LotPlanFreeHu excludes all result boxes';
GO
