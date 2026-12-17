/*
 Migration 360: usp_FVN_ComponentReceipt_PostScheduled without INSERT ... EXEC.
 Apply after 326, together with the matching application build (ComponentReceivingRepository reads every result set).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63900,N'Migration 360 chỉ chạy trên FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_PostScheduled',N'P') IS NULL THROW 63901,N'Chạy migration 326 trước.',1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_PostScheduled
    @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(500),
    @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
    @IdempotencyKey nvarchar(180),@DeliveryScheduleId bigint=NULL,
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        /* No INSERT ... EXEC here: it turns any ROLLBACK inside usp_FVN_ComponentReceipt_Post into error 3915
           and hides the real error. The receipt line is read back by IdempotencyKey instead.
           Result sets of the inner procedures now reach the client, which must read all of them. */
        DECLARE @WasExisting bit;
        SET @WasExisting=CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey) THEN 1 ELSE 0 END;
        EXEC MES.usp_FVN_ComponentReceipt_Post
            @SiteCode=@SiteCode,@ReceiptNo=@ReceiptNo,@QrPayload=@QrPayload,
            @Quantity=@Quantity,@TargetSlotId=@TargetSlotId,@ReceivedBy=@ReceivedBy,
            @IdempotencyKey=@IdempotencyKey,@LabelTemplateCode=@LabelTemplateCode,
            @LabelTemplateVersion=@LabelTemplateVersion;

        DECLARE @ReceiptLineId bigint,@ComponentLotId bigint,@PurchaseOrderLineId bigint,
                @ExistingScheduleId bigint,@ScheduleStatus varchar(16);
        SELECT @ReceiptLineId=ComponentReceiptLineId,@ComponentLotId=ComponentLotId
        FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
        SELECT @ExistingScheduleId=DeliveryScheduleId
        FROM MES.FVN_ComponentReceiptLine
        WHERE ComponentReceiptLineId=@ReceiptLineId;
        IF @ReceiptLineId IS NULL THROW 62630,N'Không tìm thấy dòng receipt sau khi ghi nhận.',1;
        IF @WasExisting=1 AND ISNULL(@ExistingScheduleId,0)<>ISNULL(@DeliveryScheduleId,0)
            THROW 62635,N'Quét lại cùng khóa idempotency phải giữ nguyên lựa chọn lịch giao ban đầu.',1;

        IF @DeliveryScheduleId IS NOT NULL
        BEGIN
            SELECT @PurchaseOrderLineId=PurchaseOrderLineId
            FROM MES.FVN_ComponentLot WHERE ComponentLotId=@ComponentLotId;

            SELECT @ScheduleStatus=Status
            FROM MES.FVN_ComponentPoDeliverySchedule
            WHERE DeliveryScheduleId=@DeliveryScheduleId
              AND PurchaseOrderLineId=@PurchaseOrderLineId;

            IF @ScheduleStatus IS NULL OR @ScheduleStatus<>'PLANNED'
                THROW 62631,N'Lịch giao không thuộc dòng PO của QR đang quét hoặc đã bị hủy.',1;

            IF @ExistingScheduleId IS NOT NULL AND @ExistingScheduleId<>@DeliveryScheduleId
                THROW 62632,N'QR đã được ghi nhận theo một lịch giao khác; không được đổi lịch khi quét lại.',1;

            IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation
                          WHERE ComponentReceiptLineId=@ReceiptLineId)
            BEGIN
                UPDATE MES.FVN_ComponentReceiptLine
                   SET DeliveryScheduleId=@DeliveryScheduleId
                 WHERE ComponentReceiptLineId=@ReceiptLineId
                   AND (DeliveryScheduleId IS NULL OR DeliveryScheduleId=@DeliveryScheduleId);
                IF @@ROWCOUNT<>1 THROW 62633,N'Không gắn được receipt vào lịch giao.',1;

                INSERT MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation
                    (DeliveryScheduleId,ComponentReceiptLineId,AllocatedQty,AllocatedBy)
                SELECT @DeliveryScheduleId,@ReceiptLineId,ReceivedQty,@ReceivedBy
                FROM MES.FVN_ComponentReceiptLine
                WHERE ComponentReceiptLineId=@ReceiptLineId;
            END;
        END
        ELSE IF @ExistingScheduleId IS NOT NULL
        BEGIN
            /* Idempotent replay may omit a schedule only if the original request was unscheduled. */
            THROW 62634,N'QR này đã gắn với lịch giao; khi quét lại phải chọn đúng lịch cũ.',1;
        END;

        COMMIT TRANSACTION;
        SELECT ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
        FROM MES.FVN_ComponentReceiptLine WHERE ComponentReceiptLineId=@ReceiptLineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='360')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('360',N'Component receipt wrapper without INSERT EXEC');
GO
