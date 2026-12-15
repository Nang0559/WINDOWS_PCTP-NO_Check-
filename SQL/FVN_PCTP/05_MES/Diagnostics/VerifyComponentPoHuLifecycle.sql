/*
 READ-ONLY diagnostics for Component PO / supplier HU lifecycle.
 Run only against a disposable validation database or after approved migration deployment.
 This script does not update stock, PO, HU, receipt, label-print or migration data.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP'
    THROW 63180,N'Diagnostic này chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='327')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='328')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='329')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='330')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='331')
    THROW 63181,N'Chưa áp dụng đủ migrations 327-331.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_HuLifecycle',N'P') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentPO_PreIssueHU',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentPO_VoidUnreceivedHU',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HULabelPrint_TerminalGuard',N'TR') IS NULL
    THROW 63182,N'Thiếu trigger hoặc read model vòng đời HU.',1;

PRINT N'1. PO đã phát hành nhưng còn ComponentLot chưa có HU gốc';
SELECT po.PurchaseOrderId,po.PurchaseOrderNo,po.SiteCode,po.Status AS PoStatus,
       cl.ComponentLotId,cl.PartNo,cl.LotNo,cl.IssuedQty,cl.ReceivedQty,cl.QrPayload
FROM MES.FVN_ComponentPurchaseOrder po
JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderId=po.PurchaseOrderId
JOIN MES.FVN_ComponentLot cl ON cl.PurchaseOrderLineId=pl.PurchaseOrderLineId
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.SiteCode=cl.SiteCode AND hu.QrPayload=cl.QrPayload
WHERE po.Status IN('RELEASED','PARTIALLY_RECEIVED')
  AND cl.Status IN('ISSUED','PARTIALLY_RECEIVED')
  AND cl.IssuedQty>cl.ReceivedQty
  AND cl.MaterialLotId IS NOT NULL
  AND hu.HandlingUnitId IS NULL
ORDER BY po.PurchaseOrderId,cl.ComponentLotId;

PRINT N'2. HU AWAITING_RECEIPT được cấp trước khi PO RELEASED';
SELECT po.PurchaseOrderId,po.PurchaseOrderNo,po.Status AS PoStatus,
       cl.ComponentLotId,hu.HandlingUnitId,hu.QrPayload,life.LifecycleState
FROM MES.FVN_ComponentPurchaseOrder po
JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderId=po.PurchaseOrderId
JOIN MES.FVN_ComponentLot cl ON cl.PurchaseOrderLineId=pl.PurchaseOrderLineId
JOIN MES.FVN_HandlingUnit hu ON hu.SiteCode=cl.SiteCode AND hu.QrPayload=cl.QrPayload
JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
WHERE po.Status IN('DRAFT','VALIDATED')
  AND life.LifecycleState='AWAITING_RECEIPT'
ORDER BY po.PurchaseOrderId,cl.ComponentLotId;

PRINT N'3. PO CANCELLED/CLOSED còn HU đang chờ nhận (kỳ vọng 0 dòng)';
SELECT po.PurchaseOrderId,po.PoNo,po.Status AS PoStatus,
       cl.ComponentLotId,cl.IssuedQty,cl.ReceivedQty,hu.HandlingUnitId,hu.QrPayload,life.LifecycleState
FROM MES.FVN_ComponentPurchaseOrder po
JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderId=po.PurchaseOrderId
JOIN MES.FVN_ComponentLot cl ON cl.PurchaseOrderLineId=pl.PurchaseOrderLineId
JOIN MES.FVN_HandlingUnit hu ON hu.SiteCode=cl.SiteCode AND hu.QrPayload=cl.QrPayload
JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
WHERE po.Status IN('CANCELLED','CLOSED')
  AND cl.IssuedQty>cl.ReceivedQty
  AND life.LifecycleState='AWAITING_RECEIPT'
ORDER BY po.PurchaseOrderId,cl.ComponentLotId;

PRINT N'4. FULL/FINAL receipt phải dùng cùng HU và bản in supplier đã PRINTED';
SELECT r.ReceiptNo,rl.ComponentReceiptLineId,a.SplitMode,
       src.HandlingUnitId AS SourceHuId,src.QrPayload AS SupplierQr,
       dst.HandlingUnitId AS ReceivedHuId,dst.QrPayload AS ReceivedQr,
       a.LabelPrintId,p.LabelSubjectType,p.LabelSubjectId,p.PrintPurpose,p.LabelTemplateCode,p.PrintStatus,p.QrPayloadSnapshot,p.PrintedAtUtc,
       rl.ReceivedAtUtc,rl.InventoryTransactionId
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
JOIN MES.FVN_HandlingUnit src ON src.HandlingUnitId=a.SourceHandlingUnitId
JOIN MES.FVN_HandlingUnit dst ON dst.HandlingUnitId=a.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=a.LabelPrintId
WHERE a.SplitMode IN('FULL','FINAL')
  AND
  (
      a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId
      OR p.LabelPrintId IS NULL
      OR p.PrintStatus<>'PRINTED'
      OR p.LabelSubjectType<>'HU'
      OR p.LabelSubjectId<>src.HandlingUnitId
      OR p.PrintPurpose NOT IN('ORIGINAL','REPRINT')
      OR p.LabelTemplateCode<>'COMPONENT_CARTON'
      OR p.QrPayloadSnapshot<>src.QrPayload
      OR dst.QrPayload<>src.QrPayload
      OR rl.InventoryTransactionId IS NULL
  )
ORDER BY rl.ReceivedAtUtc DESC;

PRINT N'5. PARTIAL receipt phải tạo HU con và giữ HU gốc AWAITING_RECEIPT';
SELECT r.ReceiptNo,rl.ComponentReceiptLineId,a.ReceivedQty,a.RemainingBeforeQty,a.RemainingAfterQty,
       src.QrPayload AS SupplierQr,dst.QrPayload AS InternalChildQr,
       srcLife.LifecycleState AS SourceLifecycle,dstLife.LifecycleState AS ChildLifecycle,
       p.PrintPurpose,p.PrintStatus,p.QrPayloadSnapshot,rl.InventoryTransactionId
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
JOIN MES.FVN_HandlingUnit src ON src.HandlingUnitId=a.SourceHandlingUnitId
JOIN MES.FVN_HandlingUnit dst ON dst.HandlingUnitId=a.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle srcLife ON srcLife.HandlingUnitId=src.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle dstLife ON dstLife.HandlingUnitId=dst.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=a.LabelPrintId
WHERE a.SplitMode='PARTIAL'
  AND
  (
      a.SourceHandlingUnitId=a.ReceivedHandlingUnitId
      OR srcLife.LifecycleState<>'AWAITING_RECEIPT'
      OR dstLife.LifecycleState<>'IN_STOCK'
      OR p.LabelPrintId IS NULL
      OR p.PrintPurpose<>'ORIGINAL'
      OR p.QrPayloadSnapshot<>dst.QrPayload
      OR rl.InventoryTransactionId IS NULL
  )
ORDER BY rl.ReceivedAtUtc DESC;

PRINT N'6. HU terminal nhưng có yêu cầu in mới sau khi đã terminal (kỳ vọng 0 dòng)';
SELECT hu.HandlingUnitId,hu.QrPayload,life.LifecycleState,life.StateChangedAtUtc,
       p.LabelPrintId,p.PrintPurpose,p.PrintStatus,p.RequestedAtUtc,p.PrintedAtUtc
FROM MES.FVN_HandlingUnit hu
JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
JOIN MES.FVN_HandlingUnitLabelPrint p
  ON p.LabelSubjectType='HU' AND p.LabelSubjectId=hu.HandlingUnitId
 AND p.QrPayloadSnapshot=hu.QrPayload
WHERE life.LifecycleState IN('VOID','RETIRED','CONSUMED','SHIPPED')
  AND p.RequestedAtUtc>life.StateChangedAtUtc
ORDER BY p.RequestedAtUtc DESC;

PRINT N'7. Một HU có nhiều record ORIGINAL thành công (cần rà soát duplicate physical label)';
SELECT p.LabelSubjectId AS HandlingUnitId,p.QrPayloadSnapshot,
       COUNT_BIG(*) AS SuccessfulOriginalPrintRows,
       MIN(p.PrintedAtUtc) AS FirstPrintedAtUtc,MAX(p.PrintedAtUtc) AS LastPrintedAtUtc
FROM MES.FVN_HandlingUnitLabelPrint p
WHERE p.LabelSubjectType='HU' AND p.PrintPurpose='ORIGINAL' AND p.PrintStatus='PRINTED'
GROUP BY p.LabelSubjectId,p.QrPayloadSnapshot
HAVING COUNT_BIG(*)>1
ORDER BY SuccessfulOriginalPrintRows DESC,p.LabelSubjectId;

PRINT N'8. Receipt đã ghi tồn nhưng thiếu HU allocation (kỳ vọng 0 dòng)';
SELECT r.ReceiptNo,rl.ComponentReceiptLineId,rl.QrPayload,rl.ReceivedQty,
       rl.InventoryTransactionId,rl.ReceivedHandlingUnitId,rl.ReceivedLabelPrintId
FROM MES.FVN_ComponentReceiptLine rl
JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
WHERE rl.InventoryTransactionId IS NOT NULL
  AND (rl.ReceivedHandlingUnitId IS NULL OR rl.ReceivedLabelPrintId IS NULL)
ORDER BY rl.ReceivedAtUtc DESC;

PRINT N'9. Migration và trigger đang hoạt động';
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('327','328','329','330','331')
ORDER BY TRY_CONVERT(int,MigrationVersion);
SELECT name,is_disabled
FROM sys.triggers
WHERE parent_id IN
(
    OBJECT_ID(N'MES.FVN_ComponentPurchaseOrder'),
    OBJECT_ID(N'MES.FVN_ComponentLot'),
    OBJECT_ID(N'MES.FVN_ComponentReceiptLine'),
    OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint')
)
AND name IN
(
    N'tr_FVN_ComponentLot_PreIssueHU',
    N'tr_FVN_ComponentPO_PreIssueHU',
    N'tr_FVN_ComponentPO_VoidUnreceivedHU',
    N'tr_FVN_ComponentReceiptLine_PoOpenGuard',
    N'tr_FVN_HULabelPrint_TerminalGuard'
)
ORDER BY name;
