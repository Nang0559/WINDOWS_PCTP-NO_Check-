/* Hoàn tác 436 về bản 329 trong repo. Nếu bản cũ trên DB khác, dùng định nghĩa đã lưu (đổi CREATE thành ALTER). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67190,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR') IS NULL THROW 67191,N'Thiếu trigger (migration 329).',1;
GO
ALTER TRIGGER MES.tr_FVN_ComponentReceiptLine_PoOpenGuard
ON MES.FVN_ComponentReceiptLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    /* A brand-new receipt row must belong to a released PO.
       The HU allocation helper and scheduled wrapper may enrich the same already-posted receipt
       after the final receipt changes the PO header to RECEIVED. Only the exact HU/print allocation
       already recorded for that receipt line is allowed; quantity, QR, slot and transaction are frozen. */
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=i.ComponentLotId
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        LEFT JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId
        WHERE
          (
              po.Status IN('CLOSED','CANCELLED')
              OR po.Status NOT IN('RELEASED','PARTIALLY_RECEIVED','RECEIVED','CLOSED','CANCELLED')
              OR
              (
                  po.Status='RECEIVED'
                  AND
                  (
                      d.ComponentReceiptLineId IS NULL
                      OR ISNULL(d.InventoryTransactionId,0)<>ISNULL(i.InventoryTransactionId,0)
                      OR ISNULL(d.ComponentLotId,0)<>ISNULL(i.ComponentLotId,0)
                      OR ISNULL(d.ComponentReceiptId,0)<>ISNULL(i.ComponentReceiptId,0)
                      OR ISNULL(d.MaterialLotId,0)<>ISNULL(i.MaterialLotId,0)
                      OR ISNULL(d.SiteCode,N'')<>ISNULL(i.SiteCode,N'')
                      OR ISNULL(d.PartNo,N'')<>ISNULL(i.PartNo,N'')
                      OR ISNULL(d.ReceivedQty,-1)<>ISNULL(i.ReceivedQty,-1)
                      OR ISNULL(d.TargetSlotId,0)<>ISNULL(i.TargetSlotId,0)
                      OR ISNULL(d.QrPayload,N'')<>ISNULL(i.QrPayload,N'')
                      OR ISNULL(d.ReceiptNo,N'')<>ISNULL(i.ReceiptNo,N'')
                      OR (d.DeliveryScheduleId IS NOT NULL
                          AND ISNULL(d.DeliveryScheduleId,0)<>ISNULL(i.DeliveryScheduleId,0))
                      OR ISNULL(d.IdempotencyKey,N'')<>ISNULL(i.IdempotencyKey,N'')
                      OR ISNULL(d.ReceivedAtUtc,CONVERT(datetime2(3),'19000101'))<>ISNULL(i.ReceivedAtUtc,CONVERT(datetime2(3),'19000101'))
                      OR ISNULL(d.ReceivedHandlingUnitId,0)<>0
                         AND ISNULL(d.ReceivedHandlingUnitId,0)<>ISNULL(i.ReceivedHandlingUnitId,0)
                      OR ISNULL(d.ReceivedLabelPrintId,0)<>0
                         AND ISNULL(d.ReceivedLabelPrintId,0)<>ISNULL(i.ReceivedLabelPrintId,0)
                      OR
                      (
                          i.ReceivedHandlingUnitId IS NOT NULL
                          AND NOT EXISTS
                          (
                              SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                              WHERE a.ComponentReceiptLineId=i.ComponentReceiptLineId
                                AND a.ReceivedHandlingUnitId=i.ReceivedHandlingUnitId
                                AND ISNULL(a.LabelPrintId,0)=ISNULL(i.ReceivedLabelPrintId,0)
                          )
                      )
                      OR
                      (
                          i.ReceivedLabelPrintId IS NOT NULL
                          AND NOT EXISTS
                          (
                              SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                              WHERE a.ComponentReceiptLineId=i.ComponentReceiptLineId
                                AND a.LabelPrintId=i.ReceivedLabelPrintId
                          )
                      )
                  )
              )
          )
    )
        THROW 62910,N'PO chưa phát hành, đã đóng hoặc đã hủy; không được ghi nhận thêm receipt mới.',1;
END;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='436';
GO
