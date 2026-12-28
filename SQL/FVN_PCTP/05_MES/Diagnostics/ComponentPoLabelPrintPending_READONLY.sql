/*
  Read-only diagnosis for stuck Component PO HU label-print requests.
  Set @PurchaseOrderNo to the PO under investigation. No rows are changed.
  A REQUESTED row must be physically reconciled before any new print request is created.
*/
SET NOCOUNT ON;
DECLARE @PurchaseOrderNo nvarchar(80)=N'PO-2026-7777';
DECLARE @HandlingUnitId bigint=NULL; -- NULL = all HU in the PO
DECLARE @LabelId varchar(36)=NULL;   -- NULL = all LabelId in the PO
DECLARE @PurchaseOrderId bigint;

SELECT @PurchaseOrderId=PurchaseOrderId
FROM MES.FVN_ComponentPurchaseOrder
WHERE PurchaseOrderNo=@PurchaseOrderNo;

IF @PurchaseOrderId IS NULL
BEGIN
    SELECT N'Không tìm thấy PO' AS Diagnostic, @PurchaseOrderNo AS PurchaseOrderNo;
    RETURN;
END;

SELECT
    po.PurchaseOrderNo,
    po.PurchaseOrderId,
    po.Status AS PurchaseOrderStatus,
    l.[LineNo],
    c.ComponentLotId,
    c.LabelId,
    li.IdempotencyKey AS LabelIdentityKey,
    hu.HandlingUnitId,
    hu.ContainerCode,
    hu.QrPayload AS CurrentHuQr,
    p.QrPayloadSnapshot AS RequestedQrSnapshot,
    CASE WHEN p.QrPayloadSnapshot=hu.QrPayload THEN CONVERT(bit,1) ELSE CONVERT(bit,0) END AS QrMatchesHu,
    hu.HandlingUnitStatus,
    life.LifecycleState,
    c.Status AS ComponentLotStatus,
    p.LabelPrintId,
    p.PrintPurpose,
    p.PrintStatus,
    p.RequestedAtUtc,
    p.RequestedBy,
    p.IdempotencyKey AS PrintIdempotencyKey,
    p.LabelTemplateCode,
    p.LabelTemplateVersion,
    p.CopyCount,
    p.PrinterName,
    p.WorkstationName,
    p.PrintedAtUtc,
    p.FailureReason,
    COUNT(*) OVER(PARTITION BY hu.HandlingUnitId) AS PendingRequestCountForHu
FROM MES.FVN_ComponentPurchaseOrder po
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=po.PurchaseOrderId
JOIN MES.FVN_ComponentLot c ON c.PurchaseOrderLineId=l.PurchaseOrderLineId
JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=c.HandlingUnitId
LEFT JOIN MES.FVN_LabelIdentity li ON li.LabelId=c.LabelId
LEFT JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
JOIN MES.FVN_HandlingUnitLabelPrint p
  ON p.LabelSubjectType='HU'
 AND p.LabelSubjectId=hu.HandlingUnitId
 AND p.PrintStatus='REQUESTED'
WHERE po.PurchaseOrderId=@PurchaseOrderId
  AND (@HandlingUnitId IS NULL OR hu.HandlingUnitId=@HandlingUnitId)
  AND (@LabelId IS NULL OR c.LabelId=@LabelId)
ORDER BY l.[LineNo],c.ComponentLotId,p.RequestedAtUtc,p.LabelPrintId;

-- Any REQUESTED print-journal entries created by this PO flow but no longer linked
-- to the current ComponentLot/HU relationship are surfaced separately for manual audit.
SELECT
    p.LabelPrintId,p.LabelSubjectType,p.LabelSubjectId,p.QrPayloadSnapshot,
    p.PrintPurpose,p.PrintStatus,p.RequestedAtUtc,p.RequestedBy,p.IdempotencyKey,
    p.LabelTemplateCode,p.LabelTemplateVersion,p.FailureReason,
    hu.HandlingUnitId AS ResolvedHandlingUnitId,
    c.ComponentLotId AS ResolvedComponentLotId,
    l.PurchaseOrderId AS ResolvedPurchaseOrderId,
    CASE
      WHEN hu.HandlingUnitId IS NULL THEN N'HU không còn tồn tại'
      WHEN c.ComponentLotId IS NULL THEN N'HU không còn liên kết ComponentLot'
      WHEN l.PurchaseOrderId<>@PurchaseOrderId THEN N'Khóa PO không khớp'
      WHEN hu.QrPayload<>p.QrPayloadSnapshot THEN N'QR snapshot khác QR HU hiện tại'
      ELSE N'Liên kết hợp lệ'
    END AS ReconciliationHint
FROM MES.FVN_HandlingUnitLabelPrint p
LEFT JOIN MES.FVN_HandlingUnit hu
  ON p.LabelSubjectType='HU' AND hu.HandlingUnitId=p.LabelSubjectId
LEFT JOIN MES.FVN_ComponentLot c ON c.HandlingUnitId=hu.HandlingUnitId
LEFT JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
WHERE p.LabelSubjectType='HU'
  AND p.PrintStatus='REQUESTED'
  AND p.IdempotencyKey LIKE N'COMPONENT-PO-'+CONVERT(nvarchar(30),@PurchaseOrderId)+N'-LOT-%'
  AND (@HandlingUnitId IS NULL OR p.LabelSubjectId=@HandlingUnitId)
  AND (@LabelId IS NULL OR c.LabelId=@LabelId)
ORDER BY p.RequestedAtUtc,p.LabelPrintId;
