/*
 Migration 329: terminal PO states close the supplier-facing HU lifecycle.
 - New receipt rows are accepted only while the PO is RELEASED / PARTIALLY_RECEIVED.
 - Existing idempotent receipt rows may still be enriched by the scheduled wrapper after the final receipt.
 - On PO CANCELLED or early CLOSED, every still-unreceived supplier HU transitions to VOID with immutable evidence.
 - Already received HU and inventory transactions are not changed.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62900,N'Migration 329 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='321')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='325')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='326')
    THROW 62901,N'Cần migrations 297, 299, 321, 325 và 326 trước migration 329.',1;
IF OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
    THROW 62902,N'Thiếu bảng receipt/ComponentLot hoặc API vòng đời HU.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='329')
    THROW 62903,N'Migration 329 đã được ghi nhận; không chạy lại.',1;
GO

IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_PoOpenGuard;
GO
CREATE TRIGGER MES.tr_FVN_ComponentReceiptLine_PoOpenGuard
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

IF OBJECT_ID(N'MES.tr_FVN_ComponentPO_VoidUnreceivedHU',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentPO_VoidUnreceivedHU;
GO
CREATE TRIGGER MES.tr_FVN_ComponentPO_VoidUnreceivedHU
ON MES.FVN_ComponentPurchaseOrder
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(Status) RETURN;
    DECLARE @HuId bigint,@PoId bigint,@PoStatus varchar(20),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT hu.HandlingUnitId,i.PurchaseOrderId,i.Status,
               COALESCE(NULLIF(LTRIM(RTRIM(i.UpdatedBy)),N''),N'MES-PO-CLOSE')
        FROM inserted i
        JOIN deleted d ON d.PurchaseOrderId=i.PurchaseOrderId
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=i.PurchaseOrderId
        JOIN MES.FVN_ComponentLot cl ON cl.PurchaseOrderLineId=l.PurchaseOrderLineId
        JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=cl.QrPayload AND hu.SiteCode=i.SiteCode
        JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
        WHERE i.Status IN('CANCELLED','CLOSED')
          AND ISNULL(d.Status,N'')<>i.Status
          AND cl.Status IN('ISSUED','PARTIALLY_RECEIVED')
          AND cl.IssuedQty>cl.ReceivedQty
          AND life.LifecycleState='AWAITING_RECEIPT';
    OPEN c;
    FETCH NEXT FROM c INTO @HuId,@PoId,@PoStatus,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Key=CONCAT(N'M329-PO-',@PoStatus,N'-',CONVERT(nvarchar(20),@PoId),N'-HU-',CONVERT(nvarchar(20),@HuId));
        EXEC MES.usp_FVN_HandlingUnit_Transition
            @HandlingUnitId=@HuId,@ToState='VOID',@EventType='VOIDED',
            @IdempotencyKey=@Key,@ActorCode=@Actor,
            @OperationId=NULL,@OperationLineId=NULL,
            @SourceDocumentType=N'COMPONENT_PO_TERMINAL',@SourceDocumentId=@PoId;
        FETCH NEXT FROM c INTO @HuId,@PoId,@PoStatus,@Actor;
    END;
    CLOSE c;
    DEALLOCATE c;
END;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('329',N'Void unreceived supplier HU on PO cancel/close and guard receipt posting');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='329';
GO
