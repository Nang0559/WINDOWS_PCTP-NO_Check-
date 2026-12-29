/* Chẩn đoán PO-2026-5555 trên QA. PHẦN A chỉ đọc. PHẦN B ghi thử rồi ROLLBACK. */
SET NOCOUNT ON; SET XACT_ABORT ON;
DECLARE @PoNo nvarchar(60)=N'PO-2026-5555',@Site nvarchar(30)=N'VN2W';
DECLARE @PoId bigint=(SELECT PurchaseOrderId FROM MES.FVN_ComponentPurchaseOrder WHERE SiteCode=@Site AND PurchaseOrderNo=@PoNo);

/* ===== A. Chỉ đọc ===== */
SELECT 'PO' AS K,PurchaseOrderId,PurchaseOrderNo,Status,OrderDate,UpdatedAtUtc,UpdatedBy
FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId=@PoId;

SELECT 'LINE' AS K,l.PurchaseOrderLineId,l.[LineNo],l.PartNo,l.OrderQty,l.ReceivedQty,l.ShortClosedQty,
       x.TemCount,x.TotalIssued,x.TotalReceived
FROM MES.FVN_ComponentPurchaseOrderLine l
OUTER APPLY(SELECT COUNT(*) TemCount,SUM(IssuedQty) TotalIssued,SUM(ReceivedQty) TotalReceived
            FROM MES.FVN_ComponentLot c WHERE c.PurchaseOrderLineId=l.PurchaseOrderLineId) x
WHERE l.PurchaseOrderId=@PoId;

SELECT 'TEM' AS K,c.ComponentLotId,c.LotNo,c.TemNo,c.Status,c.IssuedQty,c.ReceivedQty,c.HandlingUnitId,
       h.HandlingUnitStatus,lc.LifecycleState,p.PrintStatus,p.PrintedAtUtc
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
OUTER APPLY(SELECT TOP(1) PrintStatus,PrintedAtUtc FROM MES.FVN_HandlingUnitLabelPrint
            WHERE LabelSubjectType='HU' AND LabelSubjectId=h.HandlingUnitId ORDER BY LabelPrintId DESC) p
WHERE l.PurchaseOrderId=@PoId ORDER BY c.TemNo;

SELECT 'RECEIPT' AS K,h.ReceiptNo,r.*
FROM MES.FVN_ComponentReceiptLine r
JOIN MES.FVN_ComponentReceipt h ON h.ComponentReceiptId=r.ComponentReceiptId
JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=r.ComponentLotId
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
WHERE l.PurchaseOrderId=@PoId ORDER BY r.ComponentReceiptLineId;

SELECT 'ALLOC' AS K,a.*
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=a.ComponentLotId
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
WHERE l.PurchaseOrderId=@PoId;

SELECT 'WORKFLOW' AS K,* FROM MES.FVN_ComponentPoWorkflowEvent WHERE PurchaseOrderId=@PoId;

SELECT 'TRIGGER' AS K,COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceiptNo') AS LineReceiptNoColumn,
       OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard')) AS Definition;

/* ===== B. Nhận thử tem chưa nhận rồi ROLLBACK (CHỈ QA). Số identity vẫn bị tiêu hao. ===== */
DECLARE @Qr nvarchar(850),@Qty decimal(19,6),@Slot int;
SELECT TOP(1) @Qr=c.QrPayload,@Qty=c.IssuedQty-c.ReceivedQty
FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
WHERE l.PurchaseOrderId=@PoId AND c.IssuedQty>c.ReceivedQty AND c.Status IN('ISSUED','PARTIALLY_RECEIVED')
ORDER BY c.TemNo;
SELECT TOP(1) @Slot=r.TargetSlotId
FROM MES.FVN_ComponentReceiptLine r JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=r.ComponentLotId
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
WHERE l.PurchaseOrderId=@PoId ORDER BY r.ComponentReceiptLineId DESC;
DECLARE @Key nvarchar(180)=CONCAT(N'DIAG-',CONVERT(nvarchar(36),NEWID()));

IF @Qr IS NOT NULL AND @Slot IS NOT NULL
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC MES.usp_FVN_ComponentReceipt_PostScheduled @SiteCode=@Site,@ReceiptNo=@Key,@QrPayload=@Qr,
             @Quantity=@Qty,@TargetSlotId=@Slot,@ReceivedBy=N'QA-DIAG',@IdempotencyKey=@Key;
        SELECT 'TEST OK (sẽ rollback)' AS KetQua;
    END TRY
    BEGIN CATCH
        SELECT ERROR_NUMBER() AS ErrorNo,ERROR_PROCEDURE() AS ErrorProc,ERROR_LINE() AS ErrorLine,ERROR_MESSAGE() AS ErrorMessage;
    END CATCH;
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END
ELSE SELECT 'Không còn tem chờ nhận hoặc chưa có receipt để lấy Slot' AS KetQua;
