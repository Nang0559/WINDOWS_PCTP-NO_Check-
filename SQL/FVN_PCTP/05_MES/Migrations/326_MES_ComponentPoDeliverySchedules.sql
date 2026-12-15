/*
 Migration 326: explicit multi-delivery schedule for component PO lines.
 - A PO line may have multiple planned delivery dates.
 - Each receipt QR scan may be linked to exactly one selected schedule.
 - Receipts without a selected schedule remain visible as unscheduled; never guess the schedule.
 - Schedule changes are audited. A schedule with posted receipt allocations cannot be edited/cancelled.
 - No stock is posted by this migration.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62600,N'Migration 326 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='325')
    THROW 62601,N'Cần migration 325 trước migration 326.',1;
IF OBJECT_ID(N'MES.FVN_ComponentPurchaseOrderLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
    THROW 62602,N'Thiếu bảng PO line / receipt line / component lot.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='326')
    THROW 62603,N'Migration 326 đã được ghi nhận; không chạy lại.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_ComponentPoDeliverySchedule',N'U') IS NULL
        EXEC(N'CREATE TABLE MES.FVN_ComponentPoDeliverySchedule
        (
            DeliveryScheduleId bigint IDENTITY(1,1) NOT NULL
                CONSTRAINT PK_FVN_ComponentPoDeliverySchedule PRIMARY KEY,
            PurchaseOrderLineId bigint NOT NULL,
            ScheduleNo int NOT NULL,
            ExpectedDeliveryDate date NOT NULL,
            PlannedQty decimal(19,6) NOT NULL,
            Status varchar(16) NOT NULL CONSTRAINT DF_FVN_ComponentPoDeliverySchedule_Status DEFAULT(''PLANNED''),
            Remarks nvarchar(500) NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentPoDeliverySchedule_CreatedAt DEFAULT SYSUTCDATETIME(),
            CreatedBy nvarchar(128) NOT NULL,
            UpdatedAtUtc datetime2(3) NULL,
            UpdatedBy nvarchar(128) NULL,
            CONSTRAINT FK_FVN_ComponentPoDeliverySchedule_Line
                FOREIGN KEY(PurchaseOrderLineId) REFERENCES MES.FVN_ComponentPurchaseOrderLine(PurchaseOrderLineId),
            CONSTRAINT UQ_FVN_ComponentPoDeliverySchedule_LineNo UNIQUE(PurchaseOrderLineId,ScheduleNo),
            CONSTRAINT CK_FVN_ComponentPoDeliverySchedule_Qty CHECK(PlannedQty>0),
            CONSTRAINT CK_FVN_ComponentPoDeliverySchedule_Status CHECK(Status IN(''PLANNED'',''CANCELLED''))
        );');

    IF OBJECT_ID(N'MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation',N'U') IS NULL
        EXEC(N'CREATE TABLE MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation
        (
            AllocationId bigint IDENTITY(1,1) NOT NULL
                CONSTRAINT PK_FVN_ComponentPoDeliveryScheduleReceiptAllocation PRIMARY KEY,
            DeliveryScheduleId bigint NOT NULL,
            ComponentReceiptLineId bigint NOT NULL,
            AllocatedQty decimal(19,6) NOT NULL,
            AllocatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentPoScheduleAllocation_At DEFAULT SYSUTCDATETIME(),
            AllocatedBy nvarchar(128) NOT NULL,
            CONSTRAINT FK_FVN_ComponentPoScheduleAllocation_Schedule
                FOREIGN KEY(DeliveryScheduleId) REFERENCES MES.FVN_ComponentPoDeliverySchedule(DeliveryScheduleId),
            CONSTRAINT FK_FVN_ComponentPoScheduleAllocation_Receipt
                FOREIGN KEY(ComponentReceiptLineId) REFERENCES MES.FVN_ComponentReceiptLine(ComponentReceiptLineId),
            CONSTRAINT UQ_FVN_ComponentPoScheduleAllocation_Receipt UNIQUE(ComponentReceiptLineId),
            CONSTRAINT CK_FVN_ComponentPoScheduleAllocation_Qty CHECK(AllocatedQty>0)
        );');

    IF OBJECT_ID(N'MES.FVN_ComponentPoDeliveryScheduleEvent',N'U') IS NULL
        EXEC(N'CREATE TABLE MES.FVN_ComponentPoDeliveryScheduleEvent
        (
            ScheduleEventId bigint IDENTITY(1,1) NOT NULL
                CONSTRAINT PK_FVN_ComponentPoDeliveryScheduleEvent PRIMARY KEY,
            DeliveryScheduleId bigint NOT NULL,
            EventType varchar(16) NOT NULL,
            ExpectedDateBefore date NULL,
            ExpectedDateAfter date NULL,
            PlannedQtyBefore decimal(19,6) NULL,
            PlannedQtyAfter decimal(19,6) NULL,
            StatusBefore varchar(16) NULL,
            StatusAfter varchar(16) NULL,
            Reason nvarchar(500) NULL,
            ActorCode nvarchar(128) NOT NULL,
            OccurredAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentPoScheduleEvent_At DEFAULT SYSUTCDATETIME(),
            CONSTRAINT FK_FVN_ComponentPoScheduleEvent_Schedule
                FOREIGN KEY(DeliveryScheduleId) REFERENCES MES.FVN_ComponentPoDeliverySchedule(DeliveryScheduleId),
            CONSTRAINT CK_FVN_ComponentPoScheduleEvent_Type CHECK(EventType IN(''CREATED'',''UPDATED'',''CANCELLED''))
        );');

    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'DeliveryScheduleId') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ComponentReceiptLine ADD DeliveryScheduleId bigint NULL;');

    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys
                  WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
                    AND name=N'FK_FVN_ComponentReceiptLine_DeliverySchedule')
        EXEC(N'ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_DeliverySchedule
            FOREIGN KEY(DeliveryScheduleId) REFERENCES MES.FVN_ComponentPoDeliverySchedule(DeliveryScheduleId);');

    IF NOT EXISTS(SELECT 1 FROM sys.indexes
                  WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentPoDeliverySchedule')
                    AND name=N'IX_FVN_ComponentPoDeliverySchedule_LineDate')
        EXEC(N'CREATE INDEX IX_FVN_ComponentPoDeliverySchedule_LineDate
            ON MES.FVN_ComponentPoDeliverySchedule(PurchaseOrderLineId,Status,ExpectedDeliveryDate,ScheduleNo);');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPoDeliverySchedule_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoDeliverySchedule_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoDeliverySchedule_Save
    @SiteCode nvarchar(30),
    @DeliveryScheduleId bigint=NULL,
    @PurchaseOrderLineId bigint,
    @ExpectedDeliveryDate date,
    @PlannedQty decimal(19,6),
    @Remarks nvarchar(500)=NULL,
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @SiteCode IS NULL OR @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId<=0
       OR @ExpectedDeliveryDate IS NULL OR @PlannedQty IS NULL OR @PlannedQty<=0
       OR @ActorCode IS NULL
        THROW 62610,N'Thiếu dòng PO, ngày giao, số lượng kế hoạch hoặc người thao tác.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @OrderQty decimal(19,6),@PoStatus varchar(20),@LineSite nvarchar(30),@CurrentDate date,
                @CurrentQty decimal(19,6),@CurrentStatus varchar(16),@ScheduleNo int,
                @Allocated decimal(19,6),@OtherPlanned decimal(19,6),@NewId bigint;
        SELECT @OrderQty=l.OrderQty,@PoStatus=po.Status,@LineSite=l.SiteCode
        FROM MES.FVN_ComponentPurchaseOrderLine l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ComponentPurchaseOrder po WITH(UPDLOCK,HOLDLOCK)
          ON po.PurchaseOrderId=l.PurchaseOrderId
        WHERE l.PurchaseOrderLineId=@PurchaseOrderLineId AND po.SiteCode=@SiteCode AND l.SiteCode=@SiteCode;
        IF @OrderQty IS NULL THROW 62611,N'Không tìm thấy dòng PO trong Site được cấp quyền.',1;
        IF @PoStatus IN('CLOSED','CANCELLED','RECEIVED')
            THROW 62612,N'PO đã đóng/hủy/nhận đủ; không thể sửa kế hoạch giao.',1;

        SET @Allocated=0;
        IF @DeliveryScheduleId IS NOT NULL
        BEGIN
            SELECT @CurrentDate=ExpectedDeliveryDate,@CurrentQty=PlannedQty,@CurrentStatus=Status
            FROM MES.FVN_ComponentPoDeliverySchedule WITH(UPDLOCK,HOLDLOCK)
            WHERE DeliveryScheduleId=@DeliveryScheduleId
              AND PurchaseOrderLineId=@PurchaseOrderLineId;
            IF @CurrentStatus IS NULL THROW 62613,N'Lịch giao không thuộc dòng PO đang chọn.',1;
            IF @CurrentStatus<>'PLANNED' THROW 62614,N'Lịch giao đã hủy.',1;
            SELECT @Allocated=ISNULL(SUM(AllocatedQty),0)
            FROM MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation
            WHERE DeliveryScheduleId=@DeliveryScheduleId;
            IF @Allocated>0
                THROW 62615,N'Lịch đã có receipt thực tế; không sửa để bảo toàn đối soát.',1;
        END;

        SELECT @OtherPlanned=ISNULL(SUM(PlannedQty),0)
        FROM MES.FVN_ComponentPoDeliverySchedule WITH(UPDLOCK,HOLDLOCK)
        WHERE PurchaseOrderLineId=@PurchaseOrderLineId AND Status='PLANNED'
          AND (@DeliveryScheduleId IS NULL OR DeliveryScheduleId<>@DeliveryScheduleId);
        IF @OtherPlanned+@PlannedQty>@OrderQty
            THROW 62616,N'Tổng số lượng các đợt giao vượt số lượng đặt của dòng PO.',1;

        IF @DeliveryScheduleId IS NULL
        BEGIN
            SELECT @ScheduleNo=ISNULL(MAX(ScheduleNo),0)+1
            FROM MES.FVN_ComponentPoDeliverySchedule WITH(UPDLOCK,HOLDLOCK)
            WHERE PurchaseOrderLineId=@PurchaseOrderLineId;
            INSERT MES.FVN_ComponentPoDeliverySchedule
                (PurchaseOrderLineId,ScheduleNo,ExpectedDeliveryDate,PlannedQty,Status,Remarks,CreatedBy)
            VALUES(@PurchaseOrderLineId,@ScheduleNo,@ExpectedDeliveryDate,@PlannedQty,'PLANNED',
                   NULLIF(LTRIM(RTRIM(@Remarks)),N''),@ActorCode);
            SET @NewId=SCOPE_IDENTITY();
            INSERT MES.FVN_ComponentPoDeliveryScheduleEvent
                (DeliveryScheduleId,EventType,ExpectedDateAfter,PlannedQtyAfter,StatusAfter,Reason,ActorCode)
            VALUES(@NewId,'CREATED',@ExpectedDeliveryDate,@PlannedQty,'PLANNED',NULLIF(LTRIM(RTRIM(@Remarks)),N''),@ActorCode);
        END
        ELSE
        BEGIN
            UPDATE MES.FVN_ComponentPoDeliverySchedule
               SET ExpectedDeliveryDate=@ExpectedDeliveryDate,PlannedQty=@PlannedQty,
                   Remarks=NULLIF(LTRIM(RTRIM(@Remarks)),N''),UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
             WHERE DeliveryScheduleId=@DeliveryScheduleId AND Status='PLANNED';
            IF @@ROWCOUNT<>1 THROW 62617,N'Không cập nhật được lịch giao.',1;
            SET @NewId=@DeliveryScheduleId;
            INSERT MES.FVN_ComponentPoDeliveryScheduleEvent
                (DeliveryScheduleId,EventType,ExpectedDateBefore,ExpectedDateAfter,
                 PlannedQtyBefore,PlannedQtyAfter,StatusBefore,StatusAfter,Reason,ActorCode)
            VALUES(@NewId,'UPDATED',@CurrentDate,@ExpectedDeliveryDate,@CurrentQty,@PlannedQty,
                   'PLANNED','PLANNED',NULLIF(LTRIM(RTRIM(@Remarks)),N''),@ActorCode);
        END;

        COMMIT TRANSACTION;
        SELECT @NewId AS DeliveryScheduleId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPoDeliverySchedule_Cancel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoDeliverySchedule_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoDeliverySchedule_Cancel
    @SiteCode nvarchar(30),
    @DeliveryScheduleId bigint,
    @Reason nvarchar(500),
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @SiteCode IS NULL OR @DeliveryScheduleId IS NULL OR @DeliveryScheduleId<=0 OR @Reason IS NULL OR @ActorCode IS NULL
        THROW 62620,N'Lịch giao, lý do hủy và người thao tác là bắt buộc.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Date date,@Qty decimal(19,6),@Status varchar(16),@Allocated decimal(19,6),@PoStatus varchar(20);
        SELECT @Date=s.ExpectedDeliveryDate,@Qty=s.PlannedQty,@Status=s.Status,@PoStatus=po.Status
        FROM MES.FVN_ComponentPoDeliverySchedule s WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=s.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        WHERE s.DeliveryScheduleId=@DeliveryScheduleId AND l.SiteCode=@SiteCode AND po.SiteCode=@SiteCode;
        IF @Status IS NULL THROW 62621,N'Không tìm thấy lịch giao trong Site được cấp quyền.',1;
        IF @PoStatus IN('CLOSED','CANCELLED','RECEIVED') THROW 62624,N'PO đã đóng/hủy/nhận đủ; không thể hủy lịch giao.',1;
        IF @Status<>'PLANNED' THROW 62622,N'Lịch giao đã hủy trước đó.',1;
        SELECT @Allocated=ISNULL(SUM(AllocatedQty),0)
        FROM MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation
        WHERE DeliveryScheduleId=@DeliveryScheduleId;
        IF @Allocated>0 THROW 62623,N'Lịch đã có receipt; không được hủy. Hãy đối soát chứng từ thực tế.',1;
        UPDATE MES.FVN_ComponentPoDeliverySchedule
           SET Status='CANCELLED',UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
         WHERE DeliveryScheduleId=@DeliveryScheduleId;
        INSERT MES.FVN_ComponentPoDeliveryScheduleEvent
            (DeliveryScheduleId,EventType,ExpectedDateBefore,PlannedQtyBefore,StatusBefore,StatusAfter,Reason,ActorCode)
        VALUES(@DeliveryScheduleId,'CANCELLED',@Date,@Qty,'PLANNED','CANCELLED',@Reason,@ActorCode);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_PostScheduled',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentReceipt_PostScheduled AS RETURN 0;');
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

        /* Capture the legacy receipt result so the client receives it only after this
           wrapper commits the schedule allocation. This avoids a streamed result set
           being consumed before the outer transaction has finished. */
        DECLARE @WasExisting bit;
        SET @WasExisting=CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey) THEN 1 ELSE 0 END;
        DECLARE @Posted TABLE
        (
            ComponentReceiptId bigint,
            ComponentReceiptLineId bigint,
            InventoryTransactionId bigint,
            ComponentLotId bigint,
            MaterialLotId bigint,
            ReceivedQty decimal(19,6)
        );
        INSERT INTO @Posted
            (ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty)
        EXEC MES.usp_FVN_ComponentReceipt_Post
            @SiteCode=@SiteCode,@ReceiptNo=@ReceiptNo,@QrPayload=@QrPayload,
            @Quantity=@Quantity,@TargetSlotId=@TargetSlotId,@ReceivedBy=@ReceivedBy,
            @IdempotencyKey=@IdempotencyKey,@LabelTemplateCode=@LabelTemplateCode,
            @LabelTemplateVersion=@LabelTemplateVersion;

        DECLARE @ReceiptLineId bigint,@ComponentLotId bigint,@PurchaseOrderLineId bigint,
                @ExistingScheduleId bigint,@ScheduleStatus varchar(16);
        SELECT @ReceiptLineId=ComponentReceiptLineId,@ComponentLotId=ComponentLotId
        FROM @Posted;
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
        FROM @Posted;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='326')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('326',N'Component PO multi-delivery schedule and receipt-to-schedule allocation');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='326';
GO
