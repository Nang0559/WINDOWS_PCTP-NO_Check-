/*
  Migration 393 post-deployment check (READ ONLY).
  Run after 391 -> 392 -> 393 on a test database. Reports definition and data
  invariants; it does not repair or update any object/data.
*/
SET NOCOUNT ON;
/* Inventory the live schema before any invariant query. */
SELECT o.type_desc AS ObjectType, s.name AS SchemaName, o.name AS ObjectName,
       c.column_id AS ColumnId, c.name AS ColumnName, TYPE_NAME(c.user_type_id) AS DataType,
       c.max_length AS MaxLength, c.is_nullable AS IsNullable
FROM sys.objects o
JOIN sys.schemas s ON s.schema_id=o.schema_id
LEFT JOIN sys.columns c ON c.object_id=o.object_id
WHERE s.name=N'MES' AND o.name IN
 (N'FVN_ProductionOutputPalletVoucher',N'FVN_ProductionOutputDistributionLine',
  N'FVN_ProductionOutputPallet',N'FVN_ProductionOutputCarton',
  N'vw_FVN_ProductionOutputPackagePrint',N'vw_FVN_ProductionOutputReceiptStatus')
ORDER BY o.name,c.column_id;

SELECT N'MES.FVN_SchemaMigration' AS ObjectName,
       CASE WHEN OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THEN N'SKIP: object missing' ELSE N'PRESENT' END AS CheckStatus;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NOT NULL
BEGIN
SELECT v.MigrationVersion,v.MigrationName,
       CASE WHEN v.MigrationVersion IN('391','392','393') THEN N'PRESENT' ELSE N'UNEXPECTED' END AS CheckStatus
FROM (VALUES('391'),('392'),('393')) req(MigrationVersion)
LEFT JOIN MES.FVN_SchemaMigration v ON v.MigrationVersion=req.MigrationVersion
ORDER BY req.MigrationVersion;

END;

IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    RETURN;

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
 (N'Receipt QR resolver accepts carton QR',CASE WHEN @CartonsDef IS NOT NULL AND CHARINDEX(N'h.QrPayload=@PalletQr',@CartonsDef)>0 AND CHARINDEX(N'l.LabelMode=''CARTON''',@CartonsDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Legacy parameter name @PalletQr is retained as an adapter.'),
 (N'Receiving slot lookup accepts carton QR',CASE WHEN @SlotsDef IS NOT NULL AND CHARINDEX(N'h.QrPayload=@PalletQr',@SlotsDef)>0 AND CHARINDEX(N'l.LabelMode=''CARTON''',@SlotsDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks direct CARTON QR lookup.'),
 (N'Warehouse worklist joins direct cartons',CASE WHEN @WorkDef IS NOT NULL AND CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks 393 worklist join replacement.'),
 (N'Receipt status view exposes direct cartons',CASE WHEN @ReceiptViewDef IS NOT NULL AND CHARINDEX(N'ct.DistributionLineId=v.DistributionLineId',@ReceiptViewDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Checks standalone carton receipt status.'),
 (N'Carton-only receipt claim requires caller transaction',CASE WHEN @ClaimDef IS NOT NULL AND CHARINDEX(N'@@TRANCOUNT=0',@ClaimDef)>0 THEN N'PASS' ELSE N'FAIL' END,N'Diagnostic only; do not alter KhoCore/ReceiptComplete transaction boundary.')
) checks(CheckName,CheckStatus,Details);

/* CARTON identity comes from the distribution line LabelMode. */
DECLARE @Voucher bit=CASE WHEN OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NOT NULL THEN 1 ELSE 0 END,
        @Line bit=CASE WHEN OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NOT NULL THEN 1 ELSE 0 END,
        @Pallet bit=CASE WHEN OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NOT NULL THEN 1 ELSE 0 END,
        @Carton bit=CASE WHEN OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NOT NULL THEN 1 ELSE 0 END;

IF @Voucher=1 AND @Line=1
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'QtyPerPallet') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'QtyPerPallet') IS NOT NULL
 EXEC(N'SELECT N''CARTON_LINE_HAS_QTY_PER_PALLET'' AS Violation,v.VoucherId,v.VoucherNo,l.LabelMode,v.QtyPerPallet,l.DistributionLineId,l.QtyPerPallet AS LineQtyPerPallet FROM MES.FVN_ProductionOutputPalletVoucher v JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId WHERE l.LabelMode=''CARTON'' AND (v.QtyPerPallet IS NOT NULL OR l.QtyPerPallet IS NOT NULL);');
ELSE SELECT N'CARTON_LINE_HAS_QTY_PER_PALLET' AS CheckName,N'SKIP: requires voucher.DistributionLineId/QtyPerPallet and line.DistributionLineId/LabelMode/QtyPerPallet' AS CheckStatus;

IF @Voucher=1 AND @Line=1 AND @Pallet=1
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'VoucherId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'LabelId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPallet',N'VoucherId') IS NOT NULL
 EXEC(N'SELECT N''CARTON_VOUCHER_HAS_PALLET_IDENTITY'' AS Violation,v.VoucherId,v.VoucherNo,l.LabelMode,v.LabelId,p.PalletId,p.LabelId AS PalletLabelId FROM MES.FVN_ProductionOutputPalletVoucher v JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId WHERE l.LabelMode=''CARTON'' AND (v.LabelId IS NOT NULL OR p.PalletId IS NOT NULL);');
ELSE SELECT N'CARTON_VOUCHER_HAS_PALLET_IDENTITY' AS CheckName,N'SKIP: requires voucher/line/pallet identity columns and line.LabelMode' AS CheckStatus;

IF @Voucher=1 AND @Line=1 AND @Carton=1 AND @Pallet=1
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPallet',N'PalletId') IS NOT NULL
 EXEC(N'SELECT N''CARTON_ROW_HAS_PALLET_OR_MISSING_DIRECT_LINE'' AS Violation,l.DistributionLineId,l.LabelMode,ct.CartonId,ct.PalletId,ct.DistributionLineId AS CartonDistributionLineId FROM MES.FVN_ProductionOutputDistributionLine l JOIN MES.FVN_ProductionOutputCarton ct ON ct.DistributionLineId=l.DistributionLineId WHERE l.LabelMode=''CARTON'' AND (ct.PalletId IS NOT NULL OR ct.DistributionLineId<>l.DistributionLineId);');
ELSE SELECT N'CARTON_ROW_HAS_PALLET_OR_MISSING_DIRECT_LINE' AS CheckName,N'SKIP: requires carton.DistributionLineId and line.LabelMode; direct carton relation cannot be checked otherwise' AS CheckStatus;

IF @Voucher=1 AND @Line=1 AND @Carton=1
 AND COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NOT NULL
 EXEC(N'SELECT N''CARTON_LINE_HAS_NO_DIRECT_CARTON'' AS Violation,l.DistributionLineId,l.LabelMode FROM MES.FVN_ProductionOutputDistributionLine l WHERE l.LabelMode=''CARTON'' AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.DistributionLineId=l.DistributionLineId AND ct.PalletId IS NULL);');
ELSE SELECT N'CARTON_LINE_HAS_NO_DIRECT_CARTON' AS CheckName,N'SKIP: requires carton.DistributionLineId and nullable/direct-line pallet relationship' AS CheckStatus;
