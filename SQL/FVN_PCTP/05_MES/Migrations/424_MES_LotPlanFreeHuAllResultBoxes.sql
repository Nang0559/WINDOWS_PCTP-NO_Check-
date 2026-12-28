/* 424 - 382 định nghĩa lại vw_FVN_LotPlanFreeHu và làm mất điều kiện của 365: thùng kết quả thứ 2..N bị coi là rảnh.
   CHƯA chạy thử trên SQL Server. Rollback: Rollback/424_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' BEGIN RAISERROR(N'Migration 424 chỉ chạy trong FVN_PCTP.',16,1); SET NOEXEC ON; END;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='424' AND MigrationName<>N'LotPlanFreeHu excludes all result boxes')
BEGIN RAISERROR(N'Số migration 424 đã được dùng cho việc khác.',16,1); SET NOEXEC ON; END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='365')
BEGIN RAISERROR(N'Cần migration 365 trước 424.',16,1); SET NOEXEC ON; END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='382')
BEGIN RAISERROR(N'Cần migration 382 trước 424.',16,1); SET NOEXEC ON; END;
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
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanResult r JOIN MES.FVN_LotPlan p ON p.LotPlanId=r.LotPlanId
                 WHERE p.PlanStatus='LINKED' AND p.SiteCode=b.SiteCode AND r.ResultQr=b.QrPayload)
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
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus='LINKED' AND p.ResultQr=b.QrPayload)
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanResult r JOIN MES.FVN_LotPlan p ON p.LotPlanId=r.LotPlanId
                 WHERE p.PlanStatus='LINKED' AND p.SiteCode=b.SiteCode AND r.ResultQr=b.QrPayload);
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='424')
   AND OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_LotPlanFreeHu')) LIKE N'%FVN[_]LotPlanResult%'
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('424',N'LotPlanFreeHu excludes all result boxes');
GO
SET NOEXEC OFF;
GO
