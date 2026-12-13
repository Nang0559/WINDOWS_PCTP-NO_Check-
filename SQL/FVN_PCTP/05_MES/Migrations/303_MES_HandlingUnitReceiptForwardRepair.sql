/*
  Migration 303 - forward repair for the partially-applied receipt/HU contract.
  SQL Server 2016 compatible; safe to rerun until ledger 303 is written.
  No existing receipt, inventory transaction, HU, label history, or lifecycle rows are backfilled/deleted.
  Does not activate Phase 1 or change legacy HU records.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60300,N'Migration 303 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    THROW 60301,N'Cần ledger migration 300 trước khi forward-repair.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303')
    THROW 60302,N'Migration 303 đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
 OR (SELECT COUNT(*) FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1)<>1
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus<>'PREPARING')
    THROW 60303,N'Phase 1 không ở PREPARING; dừng để đối soát.',1;
IF OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleTransition',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') IS NULL
    THROW 60304,N'Thiếu API/bảng nền cho receipt-HU repair.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
    THROW 60305,N'Có HU chứa nhiều dòng content; dừng, không tự sửa dữ liệu.',1;
IF NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') AND name=N'@LabelTemplateCode')
 OR NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') AND name=N'@LabelTemplateVersion')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P')) NOT LIKE N'%@ReceiptLineId=@ReceiptLineId%'
    THROW 60306,N'Receipt_Post chưa truyền ReceiptLineId và label template vào helper.',1;

BEGIN TRY
    BEGIN TRANSACTION;
    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD ReceivedHandlingUnitId bigint NULL;
    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD ReceivedLabelPrintId bigint NULL;
    IF OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation
        (
            AllocationId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentReceiptHandlingUnitAllocation PRIMARY KEY,
            ComponentReceiptLineId bigint NOT NULL,
            ComponentLotId bigint NOT NULL,
            SourceHandlingUnitId bigint NOT NULL,
            ReceivedHandlingUnitId bigint NOT NULL,
            LabelPrintId bigint NULL,
            ReceivedQty decimal(19,6) NOT NULL,
            RemainingBeforeQty decimal(19,6) NOT NULL,
            RemainingAfterQty decimal(19,6) NOT NULL,
            SplitMode varchar(12) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentReceiptHUAllocation_CreatedAt DEFAULT SYSUTCDATETIME(),
            CreatedBy nvarchar(128) NOT NULL,
            CONSTRAINT UQ_FVN_ComponentReceiptHUAllocation_Line UNIQUE(ComponentReceiptLineId),
            CONSTRAINT CK_FVN_ComponentReceiptHUAllocation_Mode CHECK(SplitMode IN('FULL','PARTIAL','FINAL')),
            CONSTRAINT CK_FVN_ComponentReceiptHUAllocation_Qty CHECK(ReceivedQty>0 AND RemainingBeforeQty>=ReceivedQty AND RemainingAfterQty>=0)
        );
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Verify partial table shape before adding constraints. */
IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'AllocationId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ComponentReceiptLineId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ComponentLotId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SourceHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'LabelPrintId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ReceivedQty') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainingBeforeQty') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainingAfterQty') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SplitMode') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'CreatedAtUtc') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'CreatedBy') IS NULL
    THROW 60307,N'Receipt-HU allocation table/columns thiếu hoặc sai cấu trúc; không tự ý sửa.',1;
IF EXISTS
(
    SELECT 1 FROM sys.columns
    WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
      AND name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId')
      AND (TYPE_NAME(user_type_id)<>'bigint' OR is_nullable<>1)
)
    THROW 60308,N'Receipt HU/LabelPrint columns có kiểu hoặc nullability không tương thích.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'FK_FVN_ComponentReceiptLine_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'FK_FVN_ComponentReceiptLine_ReceivedLabelPrint')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedLabelPrint
            FOREIGN KEY(ReceivedLabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_Line')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Line
            FOREIGN KEY(ComponentReceiptLineId) REFERENCES MES.FVN_ComponentReceiptLine(ComponentReceiptLineId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_SourceHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_SourceHU
            FOREIGN KEY(SourceHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_Print')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Print
            FOREIGN KEY(LabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);
    IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'UX_FVN_ComponentReceiptLine_ReceivedHU')
        CREATE UNIQUE INDEX UX_FVN_ComponentReceiptLine_ReceivedHU
            ON MES.FVN_ComponentReceiptLine(ReceivedHandlingUnitId)
            WHERE ReceivedHandlingUnitId IS NOT NULL;
    IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent') AND name=N'UX_FVN_HandlingUnitContent_OneLotPerHU')
        CREATE UNIQUE INDEX UX_FVN_HandlingUnitContent_OneLotPerHU
            ON MES.FVN_HandlingUnitContent(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                  WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK')
        INSERT MES.FVN_HandlingUnitLifecycleTransition(FromState,ToState,EventType)
        VALUES('IN_STOCK','IN_STOCK','RECEIVED_INTO_STOCK');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(128),
    @ReceiptLineId bigint,@LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60053,N'Helper phải chạy trong transaction nhận linh kiện.',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ReceiptLineId IS NULL
       OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 60054,N'ComponentLot, số lượng, ReceiptLineId và Actor là bắt buộc.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE ComponentReceiptLineId=@ReceiptLineId AND ReceivedHandlingUnitId IS NOT NULL)
        THROW 60069,N'Dòng receipt đã được phân bổ HU; không được chạy helper lần hai.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @IssuedQty decimal(19,6),@TotalReceivedQty decimal(19,6),
            @RemainingBefore decimal(19,6),@RemainingAfter decimal(19,6),
            @SourceHuId bigint,@SourceSite nvarchar(30),@SourceStatus varchar(16),
            @SourceQty decimal(19,6),@SourceLife varchar(24),
            @ReceivedHuId bigint,@ReceivedQr nvarchar(120),@NewUid uniqueidentifier,
            @NewCode nvarchar(80),
            @PrintKey nvarchar(180),@PrintId bigint,@SplitMode varchar(12),@Lock int,@TransitionKey nvarchar(180);

    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@Qr=c.QrPayload,
           @MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @IssuedQty=c.IssuedQty,@TotalReceivedQty=c.ReceivedQty
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 60055,N'Không tìm thấy component tem.',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL
        THROW 60056,N'Component tem chưa liên kết đầy đủ MaterialLot/PartNo.',1;
    IF NULLIF(LTRIM(RTRIM(@Qr)),N'') IS NULL OR LEN(@Qr)>120
        THROW 60057,N'QR tem rỗng hoặc vượt giới hạn 120 ký tự của HU.',1;
    IF @TotalReceivedQty<@Quantity OR @IssuedQty<@TotalReceivedQty
        THROW 60058,N'Số lượng receipt/component lot không hợp lệ.',1;

    SET @RemainingBefore=@IssuedQty-(@TotalReceivedQty-@Quantity);
    SET @RemainingAfter=@IssuedQty-@TotalReceivedQty;
    IF @RemainingBefore<=0 OR @RemainingAfter<0 OR @Quantity>@RemainingBefore
        THROW 60059,N'Số lượng nhận vượt phần còn lại của component LOT.',1;

    DECLARE @Resource nvarchar(255);
    SET @Resource=CONCAT(N'FVN_TemHandlingUnit:',@Qr);
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60060,N'Không khóa được component tem.',1;

    SELECT @SourceHuId=HandlingUnitId,@SourceSite=SiteCode,@SourceStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;

    IF @SourceHuId IS NULL
    BEGIN
        SET @NewCode=LEFT(CONCAT(N'TEM-',@LotNo,N'-',CONVERT(nvarchar(10),@TemNo)),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@NewCode,@Qr,'BOX',CASE WHEN @RemainingAfter>0 THEN 'OPEN' ELSE 'SEALED' END,
               @Actor,CASE WHEN @RemainingAfter>0 THEN NULL ELSE @Actor END,
               CASE WHEN @RemainingAfter>0 THEN NULL ELSE SYSUTCDATETIME() END);
        SET @SourceHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@SourceHuId,@MaterialLotId,@Part,@InternalLot,NULL,
               CASE WHEN @RemainingAfter>0 THEN @RemainingAfter ELSE @Quantity END,@Actor);

        IF @RemainingAfter>0
        BEGIN
            SET @TransitionKey=CONCAT(N'M303-CR-SOURCE-',CONVERT(nvarchar(20),@ReceiptLineId));
            EXEC MES.usp_FVN_HandlingUnit_Transition
                @HandlingUnitId=@SourceHuId,@ToState='AWAITING_RECEIPT',@EventType='PRODUCTION_RELEASED',
                @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
                @SourceDocumentType=N'COMPONENT_RECEIPT',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        END;
        ELSE
        BEGIN
            SET @TransitionKey=CONCAT(N'M303-CR-FULL-',CONVERT(nvarchar(20),@ReceiptLineId));
            EXEC MES.usp_FVN_HandlingUnit_Transition
                @HandlingUnitId=@SourceHuId,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
                @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
                @SourceDocumentType=N'COMPONENT_RECEIPT',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        END;
    END
    ELSE
    BEGIN
        IF @SourceSite<>@Site OR @SourceStatus<>'OPEN'
            THROW 60061,N'HU QR nguồn đang nhận phải thuộc Site và ở trạng thái OPEN.',1;
        SELECT @SourceQty=c.PackedQty
        FROM MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK)
        WHERE c.HandlingUnitId=@SourceHuId AND c.MaterialLotId=@MaterialLotId AND c.PartNo=@Part;
        IF @SourceQty IS NULL OR @SourceQty<>@RemainingBefore
            THROW 60062,N'Số lượng HU QR nguồn không khớp số lượng chưa nhận trước giao dịch.',1;
        SET @SourceLife=NULL;
        SELECT @SourceLife=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@SourceHuId;
        IF @SourceLife<>'AWAITING_RECEIPT'
            THROW 60063,N'HU QR nguồn không ở AWAITING_RECEIPT; cần đối soát trước khi nhận tiếp.',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=CASE WHEN @RemainingAfter>0 THEN @RemainingAfter ELSE @Quantity END,
               AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@SourceHuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
        IF @@ROWCOUNT<>1 THROW 60064,N'Không cập nhật được số lượng còn lại trên HU nguồn.',1;
        IF @RemainingAfter=0
        BEGIN
            UPDATE MES.FVN_HandlingUnit
               SET HandlingUnitStatus='SEALED',SealedBy=@Actor,SealedAtUtc=SYSUTCDATETIME()
             WHERE HandlingUnitId=@SourceHuId AND HandlingUnitStatus='OPEN';
            IF @@ROWCOUNT<>1 THROW 60070,N'Không thể niêm phong HU nguồn sau lần nhận cuối.',1;
            SET @TransitionKey=CONCAT(N'M303-CR-FINAL-',CONVERT(nvarchar(20),@ReceiptLineId));
            EXEC MES.usp_FVN_HandlingUnit_Transition
                @HandlingUnitId=@SourceHuId,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
                @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
                @SourceDocumentType=N'COMPONENT_RECEIPT',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        END;
    END;

    IF @RemainingAfter>0
    BEGIN
        IF NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'') IS NULL
           OR NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'') IS NULL
            THROW 60065,N'Nhận một phần cần LabelTemplateCode/Version để phát hành và in QR HU riêng.',1;

        SET @NewUid=NEWID();
        SET @ReceivedQr=CONCAT(N'FVN-HU:',CONVERT(nvarchar(36),@NewUid));
        SET @NewCode=CONCAT(N'HU-',REPLACE(CONVERT(nvarchar(36),@NewUid),N'-',N''));
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@NewUid,@Site,@NewCode,@ReceivedQr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
        SET @ReceivedHuId=CONVERT(bigint,SCOPE_IDENTITY());

        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@ReceivedHuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
        SET @TransitionKey=CONCAT(N'M303-CR-OUTPUT-',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition
            @HandlingUnitId=@ReceivedHuId,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
            @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
            @SourceDocumentType=N'COMPONENT_RECEIPT',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;

        SET @PrintKey=CONCAT(N'M303-CR-PRINT-',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest
            @QrPayload=@ReceivedQr,@PrintPurpose='ORIGINAL',@ReprintReason=NULL,
            @PreviousLabelDisposition=NULL,@ReplacesLabelPrintId=NULL,
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @CopyCount=1,@RequestedBy=@Actor,@IdempotencyKey=@PrintKey;
        SELECT @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey=@PrintKey;
        IF @PrintId IS NULL THROW 60066,N'Không tạo được yêu cầu in tem cho HU nhận một phần.',1;
        SET @SplitMode='PARTIAL';
    END
    ELSE
    BEGIN
        SET @ReceivedHuId=@SourceHuId;
        SET @ReceivedQr=@Qr;
        SET @PrintId=NULL;
        SET @SplitMode=CASE WHEN @RemainingBefore=@Quantity THEN 'FULL' ELSE 'FINAL' END;
    END;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,LabelPrintId,
         ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy)
    VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@ReceivedHuId,@PrintId,
           @Quantity,@RemainingBefore,@RemainingAfter,@SplitMode,@Actor);

    UPDATE MES.FVN_ComponentReceiptLine
       SET ReceivedHandlingUnitId=@ReceivedHuId,ReceivedLabelPrintId=@PrintId
    WHERE ComponentReceiptLineId=@ReceiptLineId AND InventoryTransactionId IS NOT NULL;
    IF @@ROWCOUNT<>1 THROW 60067,N'Không gắn được HU nhận thực tế vào dòng receipt.',1;
END;
GO

IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
    EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle
ON MES.FVN_ComponentReceiptLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Posting bit=ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_COMPONENT_RECEIPT_POST'')),0);

    IF @Posting<>1 AND EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE i.InventoryTransactionId IS NOT NULL AND i.ReceivedHandlingUnitId IS NULL
    )
        THROW 60051,N''Receipt đã ghi sổ nhưng không gắn HU nhận thực tế; không được bỏ qua bước split/allocate HU.'',1;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        LEFT JOIN MES.FVN_ComponentReceiptHandlingUnitAllocation a
          ON a.ComponentReceiptLineId=i.ComponentReceiptLineId
        LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=i.ReceivedHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitContent c
          ON c.HandlingUnitId=i.ReceivedHandlingUnitId AND c.MaterialLotId=i.MaterialLotId AND c.PartNo=i.PartNo
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=i.ReceivedHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=i.ReceivedLabelPrintId
        WHERE i.ReceivedHandlingUnitId IS NOT NULL
          AND
          (
              a.ComponentReceiptLineId IS NULL
              OR h.HandlingUnitId IS NULL OR h.SiteCode<>i.SiteCode
              OR c.HandlingUnitContentId IS NULL OR c.PackedQty<>i.ReceivedQty
              OR ISNULL(l.LifecycleState,'''')<>''IN_STOCK''
              OR ISNULL(a.ReceivedHandlingUnitId,0)<>i.ReceivedHandlingUnitId
              OR ISNULL(a.LabelPrintId,0)<>ISNULL(i.ReceivedLabelPrintId,0)
              OR (a.SplitMode=''PARTIAL'' AND
                  (p.LabelPrintId IS NULL OR p.LabelSubjectType<>''HU'' OR p.LabelSubjectId<>i.ReceivedHandlingUnitId
                   OR p.PrintPurpose<>''ORIGINAL''))
          )
    )
        THROW 60052,N''Mapping receipt-HU không khớp audit, Site, LOT, số lượng, lifecycle hoặc yêu cầu in tem.'',1;
END;');
GO

/* Verify the contracts repaired by this forward-only migration. */
IF NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') AND name=N'@ReceiptLineId')
 OR NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') AND name=N'@LabelTemplateCode')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P')) NOT LIKE N'%INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation%'
    THROW 60309,N'ComponentLot HU helper chưa có receipt allocation contract.',1;
IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL
    THROW 60310,N'Thiếu receipt-HU schema/trigger sau forward-repair.',1;
IF NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') AND name=N'@AllowPartial')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) NOT LIKE N'%@AllowPartial=@AllowPartial%'
    THROW 60311,N'Delivery_Confirm chưa giữ @AllowPartial wiring.',1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) NOT LIKE N'%59954%'
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) NOT LIKE N'%FVN_HU_OPERATION_POST%'
    THROW 60312,N'Operation_Post thiếu output label gate hoặc command flag.',1;

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('303',N'Forward repair receipt-HU allocation schema, helper, lifecycle guards and final-receipt sealing');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303';
GO
