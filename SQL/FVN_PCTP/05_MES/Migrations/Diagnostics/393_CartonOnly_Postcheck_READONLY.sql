/*
  Migration 393 post-deployment check (READ ONLY).
  Run after 391 -> 392 -> 393 on a test database. Reports definition and data
  invariants; it does not repair or update any object/data.
*/
SET NOCOUNT ON;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 67930,N'MES.FVN_SchemaMigration is missing.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
    THROW 67931,N'Production output tables required by migration 393 are missing.',1;

SELECT v.MigrationVersion,v.MigrationName,
       CASE WHEN v.MigrationVersion IN('391','392','393') THEN N'PRESENT' ELSE N'UNEXPECTED' END AS CheckStatus
FROM (VALUES('391'),('392'),('393')) req(MigrationVersion)
LEFT JOIN MES.FVN_SchemaMigration v ON v.MigrationVersion=req.MigrationVersion
ORDER BY req.MigrationVersion;

DECLARE @SaveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save',N'P')),
        @SaveLabelsDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels',N'P')),
        @PlanDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan',N'P')),
        @BuildDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P')),
        @PrintDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_ProductionOutputPackagePrint',N'V')),
        @CartonsDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'P')),
        @SlotsDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceivingSlots',N'P')),
        @WorkDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P')),
        @ReceiptViewDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_ProductionOutputReceiptStatus',N'V')),
        @ClaimDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'P'));

SELECT CheckName,CheckStatus,Details
FROM (VALUES
 (N'Save removes 391 synthetic QtyPerPallet branch',CASE WHEN @SaveDef IS NOT NULL AND CHARINDEX(N'UPDATE r SET QtyPerPallet=CASE WHEN r.Qty>9999',@SaveDef)=0 THEN N'PASS' ELSE N'FAIL' END,N'Expected 393 removal of temporary 391 marker writer.'),
 (N'SaveWithLabels keeps CARTON QtyPerPallet NULL',CASE WHEN @SaveLabelsDef IS NOT NULL AND CHARINDEX(N'WHEN j.LabelMode=''CARTON'' THEN NULL',@SaveLabelsDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks replacement branch in SaveWithLabels.'),
 (N'PackagePlan has direct CARTON path and CARTON LabelId allocator',CASE WHEN @PlanDef IS NOT NULL AND CHARINDEX(N'@Mode<>''CARTON''',@PlanDef)>0 AND CHARINDEX(N'@LabelType=''CARTON''',@PlanDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'PALLET delegates to preserved legacy implementation; CARTON allocates carton labels.'),
 (N'PackageBuild creates direct carton rows',CASE WHEN @BuildDef IS NOT NULL AND CHARINDEX(N'@Mode<>''CARTON''',@BuildDef)>0 AND CHARINDEX(N'VALUES(NULL,@DistributionLineId,@HuId',@BuildDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks CARTON branch inserts with PalletId NULL and DistributionLineId.'),
 (N'Print view follows direct carton relation',CASE WHEN @PrintDef IS NOT NULL AND CHARINDEX(N'ct.DistributionLineId=v.DistributionLineId',@PrintDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks standalone cartons are exposed by print view.'),
 (N'Receipt QR resolver accepts carton QR',CASE WHEN @CartonsDef IS NOT NULL AND CHARINDEX(N'h.QrPayload=@PalletQr',@CartonsDef)>0 AND CHARINDEX(N'v.PackageMode=''CARTON''',@CartonsDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Legacy parameter name @PalletQr is retained as an adapter.'),
 (N'Receiving slot lookup accepts carton QR',CASE WHEN @SlotsDef IS NOT NULL AND CHARINDEX(N'h.QrPayload=@PalletQr',@SlotsDef)>0 AND CHARINDEX(N'v.PackageMode=''CARTON''',@SlotsDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks direct CARTON QR lookup.'),
 (N'Warehouse worklist joins direct cartons',CASE WHEN @WorkDef IS NOT NULL AND CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks 393 worklist join replacement.'),
 (N'Receipt status view exposes direct cartons',CASE WHEN @ReceiptViewDef IS NOT NULL AND CHARINDEX(N'ct.DistributionLineId=v.DistributionLineId',@ReceiptViewDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks standalone carton receipt status.'),
 (N'Carton-only receipt claim requires caller transaction',CASE WHEN @ClaimDef IS NOT NULL AND CHARINDEX(N'@@TRANCOUNT=0',@ClaimDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Diagnostic only; do not alter KhoCore/ReceiptComplete transaction boundary.')
) checks(CheckName,CheckStatus,Details);

/* Expected invariant rows: zero. */
SELECT N'CARTON_LINE_HAS_QTY_PER_PALLET' AS Violation,
       v.VoucherId,v.VoucherNo,v.PackageMode,v.QrPayload,v.LabelId,v.QtyPerPallet,
       l.DistributionLineId,l.LabelMode,l.QtyPerPallet AS LineQtyPerPallet
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
WHERE v.PackageMode='CARTON' AND (v.QtyPerPallet IS NOT NULL OR l.LabelMode<>'CARTON' OR l.QtyPerPallet IS NOT NULL);

SELECT N'CARTON_VOUCHER_HAS_PALLET_IDENTITY' AS Violation,
       v.VoucherId,v.VoucherNo,v.QrPayload,v.LabelId,p.PalletId,p.PalletNo,p.QrPayload AS PalletQr,p.LabelId AS PalletLabelId
FROM MES.FVN_ProductionOutputPalletVoucher v
LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
WHERE v.PackageMode='CARTON'
  AND (v.QrPayload IS NOT NULL OR v.LabelId IS NOT NULL OR p.PalletId IS NOT NULL);

SELECT N'CARTON_ROW_HAS_PALLET_OR_MISSING_DIRECT_LINE' AS Violation,
       v.VoucherId,v.VoucherNo,v.DistributionLineId,ct.CartonId,ct.PalletId,ct.DistributionLineId AS CartonDistributionLineId
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputCarton ct
  ON ct.DistributionLineId=v.DistributionLineId OR ct.PalletId IN
     (SELECT p.PalletId FROM MES.FVN_ProductionOutputPallet p WHERE p.VoucherId=v.VoucherId)
WHERE v.PackageMode='CARTON'
  AND (ct.PalletId IS NOT NULL OR ct.DistributionLineId<>v.DistributionLineId);

SELECT N'CARTON_VOUCHER_HAS_NO_DIRECT_CARTON' AS Violation,
       v.VoucherId,v.VoucherNo,v.DistributionLineId
FROM MES.FVN_ProductionOutputPalletVoucher v
WHERE v.PackageMode='CARTON'
  AND NOT EXISTS
      (SELECT 1 FROM MES.FVN_ProductionOutputCarton ct
       WHERE ct.DistributionLineId=v.DistributionLineId AND ct.PalletId IS NULL);
