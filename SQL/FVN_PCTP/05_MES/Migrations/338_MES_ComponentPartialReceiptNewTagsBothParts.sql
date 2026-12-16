/*
 Migration 338: nhận một phần = tách thùng, CẢ HAI phần đều dán tem mới.
 - Phần đã nhận: HU mới (như migration 331).
 - Phần còn thiếu: tem mới FVN1|LOT|TEM (số tem kế tiếp), AWAITING_RECEIPT, phải in và gửi NCC.
 - Tem gốc: VOID. Liên kết gốc -> mới lưu tại MES.FVN_ComponentTagReissue.
 Kèm sửa: cấp tem mới bị chặn vì HU mới ở CREATED (trigger 300); bản in REPRINT đã PRINTED bị trigger 321 từ chối;
 tem in cho phần còn thiếu lấy SL cả LOT. Không backfill các lần nhận một phần đã ghi sổ. SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63800,N'Migration 338 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN('321','325','327','331','337'))<>5
    THROW 63803,N'Cần migrations 321, 325, 327, 331 và 337 trước migration 338.',1;
GO
IF OBJECT_ID(N'MES.FVN_ComponentTagReissue',N'U') IS NULL
    CREATE TABLE MES.FVN_ComponentTagReissue
    (
        TagReissueId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentTagReissue PRIMARY KEY,
        ComponentReceiptLineId bigint NOT NULL CONSTRAINT UQ_FVN_ComponentTagReissue_Line UNIQUE,
        ComponentLotId bigint NOT NULL,
        OldHandlingUnitId bigint NOT NULL,
        NewHandlingUnitId bigint NOT NULL,
        OldTemNo int NOT NULL,
        NewTemNo int NOT NULL,
        OldQrPayload nvarchar(500) NOT NULL,
        NewQrPayload nvarchar(500) NOT NULL,
        RemainingQty decimal(19,6) NOT NULL,
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentTagReissue_At DEFAULT SYSUTCDATETIME()
    );
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_EnsurePreIssueHU
    @ComponentLotId bigint,
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 62510,N'Helper phải chạy trong transaction phát hành PO.',1;
    IF @ComponentLotId IS NULL OR @ComponentLotId<=0
       OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 62511,N'ComponentLotId và ActorCode là bắt buộc.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@IssuedQty decimal(18,3),
            @ReceivedQty decimal(18,3),@LotStatus varchar(20),@PoStatus varchar(20),
            @HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),@Life varchar(24),
            @Packed decimal(19,6),@ContentCount int,@InternalLot nvarchar(120),@Lock int,@Resource nvarchar(255),
            @Code nvarchar(80),@Actor nvarchar(128);
    SET @Actor=LEFT(LTRIM(RTRIM(@ActorCode)),128);

    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,
           @Qr=c.QrPayload,@MaterialLotId=c.MaterialLotId,@IssuedQty=c.IssuedQty,
           @ReceivedQty=c.ReceivedQty,@LotStatus=c.Status,@PoStatus=po.Status,
           @InternalLot=ml.LotNo
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;

    IF @Site IS NULL THROW 62512,N'Không tìm thấy ComponentLot/PO.',1;
    IF @LotStatus='CANCELLED' OR @PoStatus IN('CANCELLED','CLOSED') RETURN;
    IF @LotStatus NOT IN('ISSUED','PARTIALLY_RECEIVED') RETURN;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL OR @IssuedQty<=@ReceivedQty
        THROW 62513,N'ComponentLot chưa có MaterialLot hoặc số lượng còn lại không hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@Qr)),N'') IS NULL OR LEN(@Qr)>120
        THROW 62514,N'QR ComponentLot rỗng hoặc vượt giới hạn QR HU 120 ký tự.',1;

    SET @Resource=N'M325-ComponentHU:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',
         @LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 62515,N'Không khóa được danh tính HU của ComponentLot.',1;

    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK)
    WHERE QrPayload=@Qr;

    IF @HuId IS NULL
    BEGIN
        SET @Code=CASE
            WHEN LEN(CONCAT(N'TEM-',@LotNo,N'-',CONVERT(nvarchar(10),@TemNo)))<=80
                THEN CONCAT(N'TEM-',@LotNo,N'-',CONVERT(nvarchar(10),@TemNo))
            ELSE CONCAT(N'TEM-',LEFT(@LotNo,55),N'-',CONVERT(nvarchar(20),@ComponentLotId))
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit
                  WHERE SiteCode=@Site AND ContainerCode=@Code AND QrPayload<>@Qr)
            THROW 62516,N'ContainerCode đã thuộc QR khác; dừng để đối soát, không tự đổi QR.',1;

        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy)
        VALUES(NEWID(),@Site,@Code,@Qr,'BOX','OPEN',@Actor);
        SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());
        SET @HuSite=@Site;
        SET @HuStatus='OPEN';
    END
    ELSE
    BEGIN
        IF @HuSite<>@Site
            THROW 62517,N'QR đã tồn tại ở Site khác với ComponentLot.',1;
        IF @HuStatus NOT IN('OPEN','SEALED')
            THROW 62518,N'HU đã ở trạng thái vật lý không thể dùng làm HU chờ nhà cung cấp.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine
                  WHERE ComponentLotId=@ComponentLotId AND InventoryTransactionId IS NOT NULL)
            THROW 62519,N'ComponentLot đã có receipt; không được đưa HU về trạng thái chờ nhận.',1;
        IF @HuStatus='SEALED'
            UPDATE MES.FVN_HandlingUnit
               SET HandlingUnitStatus='OPEN',SealedBy=NULL,SealedAtUtc=NULL
             WHERE HandlingUnitId=@HuId AND HandlingUnitStatus='SEALED';
    END;

    SELECT @Life=LifecycleState
    FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
    WHERE HandlingUnitId=@HuId;

    IF @Life='CREATED'
    BEGIN
        /* Trigger 300 gan CREATED ngay khi tao HU; chuyen dung ma tran vong doi sang cho nhan. */
        DECLARE @PreKey nvarchar(180)=CONCAT(N'M338-PREISSUE-',CONVERT(nvarchar(20),@HuId));
        EXEC MES.usp_FVN_HandlingUnit_Transition
            @HandlingUnitId=@HuId,@ToState='AWAITING_RECEIPT',@EventType='PRODUCTION_RELEASED',
            @IdempotencyKey=@PreKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
            @SourceDocumentType=N'COMPONENT_PO_LOT',@SourceDocumentId=@ComponentLotId,@ReturnResult=0;
        SET @Life='AWAITING_RECEIPT';
    END;

    IF @Life IS NULL
    BEGIN
        INSERT MES.FVN_HandlingUnitLifecycle
            (HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
        VALUES(@HuId,'AWAITING_RECEIPT',SYSUTCDATETIME(),@Actor);
        SET @Life='AWAITING_RECEIPT';
    END
    ELSE IF @Life<>'AWAITING_RECEIPT'
        THROW 62520,N'Lifecycle HU không phải AWAITING_RECEIPT; cần đối soát trước khi cấp tem PO.',1;

    SELECT @ContentCount=COUNT(*),@Packed=SUM(PackedQty)
    FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK)
    WHERE HandlingUnitId=@HuId;

    IF ISNULL(@ContentCount,0)=0
    BEGIN
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@IssuedQty-@ReceivedQty,@Actor);
        SET @Packed=@IssuedQty-@ReceivedQty;
        SET @ContentCount=1;
    END
    ELSE IF @ContentCount<>1 OR NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitContent
        WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId
          AND PartNo=@Part AND PackedQty=@IssuedQty-@ReceivedQty
    )
        THROW 62521,N'Nội dung/số lượng HU không khớp số lượng ComponentLot còn phải nhận.',1;

    IF NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent
        WHERE HandlingUnitId=@HuId
          AND EventType='HU_CREATED'
          AND ToState='AWAITING_RECEIPT'
    )
    AND NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent
        WHERE IdempotencyKey=N'M325-COMP-HU-'+CONVERT(nvarchar(30),@ComponentLotId)
    )
    BEGIN
        INSERT MES.FVN_HandlingUnitLifecycleEvent
            (HandlingUnitId,EventType,FromState,ToState,QuantityBefore,QuantityAfter,
             SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
        VALUES(@HuId,'HU_CREATED',NULL,'AWAITING_RECEIPT',0,@IssuedQty-@ReceivedQty,
               N'COMPONENT_PO_LOT',@ComponentLotId,
               N'M325-COMP-HU-'+CONVERT(nvarchar(30),@ComponentLotId),@Actor);
    END;
END;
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

        SET @PrintKey=CONCAT(N'M321-CR-PRINT-',CONVERT(nvarchar(20),@ReceiptLineId));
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
        /* FULL / FINAL receipt must consume the exact supplier label already printed at PO release.
           Do not create another ORIGINAL print request for the same QR at receiving time. */
        SET @ReceivedHuId=@SourceHuId;
        SET @ReceivedQr=@Qr;
        SELECT TOP(1) @PrintId=LabelPrintId
        FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelSubjectType='HU'
          AND LabelSubjectId=@SourceHuId
          AND QrPayloadSnapshot=@Qr
          AND LabelTemplateCode=N'COMPONENT_CARTON'
          AND PrintStatus='PRINTED'
        ORDER BY PrintedAtUtc DESC,LabelPrintId DESC;
        IF @PrintId IS NULL
            THROW 63131,N'Không tìm thấy bản in tem nhà cung cấp đã xác nhận PRINTED cho QR HU gốc. Không thể hoàn tất nhận đủ bằng tem chưa phát hành.',1;
        SET @SplitMode=CASE WHEN @RemainingBefore=@Quantity THEN 'FULL' ELSE 'FINAL' END;
    END;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,LabelPrintId,
         ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy)
    VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@ReceivedHuId,@PrintId,
           @Quantity,@RemainingBefore,@RemainingAfter,@SplitMode,@Actor);

    IF @RemainingAfter>0
    BEGIN
        /* Phan con thieu cung nhan tem MOI; tem goc dang nam tren thung trong kho bi huy. */
        DECLARE @OldTemNo int=@TemNo,@NewTemNo int,@NewQr nvarchar(500),@NewHuId bigint,
                @VoidKey nvarchar(180)=CONCAT(N'M338-REISSUE-VOID-',CONVERT(nvarchar(20),@ReceiptLineId)),
                @LotResource nvarchar(255)=CONCAT(N'FVN_ComponentLot:',@Site,N':',@LotNo);
        EXEC @Lock=sys.sp_getapplock @Resource=@LotResource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 63801,N'Không khóa được LOT để cấp số tem mới.',1;
        SELECT @NewTemNo=ISNULL(MAX(TemNo),0)+1 FROM MES.FVN_ComponentLot WHERE LotNo=@LotNo;
        SET @NewQr=CONCAT(N'FVN1|',@LotNo,N'|',CONVERT(nvarchar(10),@NewTemNo));

        EXEC MES.usp_FVN_HandlingUnit_Transition
            @HandlingUnitId=@SourceHuId,@ToState='VOID',@EventType='VOIDED',
            @IdempotencyKey=@VoidKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
            @SourceDocumentType=N'COMPONENT_RECEIPT',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;

        UPDATE MES.FVN_ComponentLot SET TemNo=@NewTemNo,QrPayload=@NewQr WHERE ComponentLotId=@ComponentLotId;
        EXEC MES.usp_FVN_ComponentLot_EnsurePreIssueHU @ComponentLotId=@ComponentLotId,@ActorCode=@Actor;
        SELECT @NewHuId=HandlingUnitId FROM MES.FVN_HandlingUnit WHERE QrPayload=@NewQr;
        IF @NewHuId IS NULL THROW 63802,N'Không cấp được tem mới cho phần còn thiếu.',1;

        INSERT MES.FVN_ComponentTagReissue
            (ComponentReceiptLineId,ComponentLotId,OldHandlingUnitId,NewHandlingUnitId,
             OldTemNo,NewTemNo,OldQrPayload,NewQrPayload,RemainingQty,CreatedBy)
        VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@NewHuId,
               @OldTemNo,@NewTemNo,@Qr,@NewQr,@RemainingAfter,@Actor);
    END;

    UPDATE MES.FVN_ComponentReceiptLine
       SET ReceivedHandlingUnitId=@ReceivedHuId,ReceivedLabelPrintId=@PrintId
    WHERE ComponentReceiptLineId=@ReceiptLineId AND InventoryTransactionId IS NOT NULL;
    IF @@ROWCOUNT<>1 THROW 60067,N'Không gắn được HU nhận thực tế vào dòng receipt.',1;
END;
GO
ALTER TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle
ON MES.FVN_ComponentReceiptLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Posting bit=ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N'FVN_COMPONENT_RECEIPT_POST')),0);

    IF @Posting<>1 AND EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE i.InventoryTransactionId IS NOT NULL AND i.ReceivedHandlingUnitId IS NULL
    )
        THROW 60051,N'Receipt đã ghi sổ nhưng không gắn HU nhận thực tế; không được bỏ qua bước split/allocate HU.',1;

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
              OR ISNULL(l.LifecycleState,'')<>'IN_STOCK'
              OR ISNULL(a.ReceivedHandlingUnitId,0)<>i.ReceivedHandlingUnitId
              OR ISNULL(a.LabelPrintId,0)<>ISNULL(i.ReceivedLabelPrintId,0)
              OR p.LabelPrintId IS NULL
              OR p.LabelSubjectType<>'HU'
              OR p.LabelSubjectId<>i.ReceivedHandlingUnitId
              OR (p.PrintPurpose<>'ORIGINAL' AND NOT (p.PrintPurpose='REPRINT' AND p.PrintStatus='PRINTED'))
          )
    )
        THROW 60052,N'Mapping receipt-HU không khớp audit, Site, LOT, số lượng, lifecycle hoặc yêu cầu tem ORIGINAL.',1;
END;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData
    @PurchaseOrderId bigint,
    @OnlyUnprinted bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0
        THROW 59530,N'PurchaseOrderId không hợp lệ.',1;
    ;WITH x AS
    (
        SELECT c.ComponentLotId,c.LotNo,c.TemNo,c.QrPayload,c.PartNo,l.PartDescription,
               CASE WHEN c.ReceivedQty<c.IssuedQty THEN c.IssuedQty-c.ReceivedQty ELSE c.IssuedQty END AS IssuedQty,
               c.LotIssueDate,l.[LineNo],
               ROW_NUMBER() OVER(PARTITION BY l.PurchaseOrderLineId ORDER BY c.ComponentLotId) AS Seq,
               h.PurchaseOrderNo,h.SiteCode,h.SupplierCode,h.SupplierNameSnapshot AS SupplierName,
               CASE WHEN EXISTS
               (
                   SELECT 1 FROM MES.FVN_ComponentLotLabelHistory old
                    WHERE old.ComponentLotId=c.ComponentLotId AND old.ActionCode='INITIAL_PRINT'
               ) OR EXISTS
               (
                   SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
                   JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId
                    WHERE hu.QrPayload=c.QrPayload AND p.PrintStatus IN('REQUESTED','PRINTED','FAILED')
               ) THEN 1 ELSE 0 END AS IsPrinted,
               (SELECT MIN(z.PrintedAtUtc) FROM
                    (SELECT p.PrintedAtUtc
                       FROM MES.FVN_HandlingUnitLabelPrint p
                       JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId
                      WHERE hu.QrPayload=c.QrPayload AND p.PrintStatus='PRINTED'
                     UNION ALL
                     SELECT old.RequestedAtUtc
                       FROM MES.FVN_ComponentLotLabelHistory old
                      WHERE old.ComponentLotId=c.ComponentLotId AND old.ActionCode='INITIAL_PRINT') z
               ) AS FirstPrintedAtUtc,
               c.Status AS LotStatus
          FROM MES.FVN_ComponentLot c
          JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
          JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId=l.PurchaseOrderId
         WHERE l.PurchaseOrderId=@PurchaseOrderId
    )
    SELECT * FROM x
     WHERE LotStatus<>'CANCELLED' AND (@OnlyUnprinted=0 OR IsPrinted=0)
     ORDER BY [LineNo],ComponentLotId;
END;
GO
ALTER VIEW MES.vw_FVN_UiComponentPoLot
AS
/* Dòng đã nhận: tem của thùng thực nhận. */
SELECT l.PurchaseOrderId, lot.SiteCode, lot.LotNo, lot.PartNo, lot.LotIssueDate, lot.IssuedQty, lot.ReceivedQty, lot.Status,
       h.ContainerCode, h.QrPayload AS ReceivedHuQr, rl.ReceivedQty AS ReceiptQty, h.HandlingUnitStatus, lp.PrintStatus
FROM MES.FVN_ComponentLot lot
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = lot.PurchaseOrderLineId
JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentLotId = lot.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = rl.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint lp ON lp.LabelPrintId = rl.ReceivedLabelPrintId
UNION ALL
/* Phần chưa nhận: tem đã cấp cho nhà cung cấp. */
SELECT l.PurchaseOrderId, lot.SiteCode, lot.LotNo, lot.PartNo, lot.LotIssueDate,
       CASE WHEN lot.ReceivedQty < lot.IssuedQty THEN lot.IssuedQty - lot.ReceivedQty ELSE lot.IssuedQty END,
       lot.ReceivedQty, lot.Status,
       h.ContainerCode, h.QrPayload, CAST(NULL AS decimal(18,3)), h.HandlingUnitStatus, lp.PrintStatus
FROM MES.FVN_ComponentLot lot
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = lot.PurchaseOrderLineId
LEFT JOIN MES.FVN_HandlingUnit h ON h.QrPayload = lot.QrPayload AND h.SiteCode = lot.SiteCode
OUTER APPLY (SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p
             WHERE p.HandlingUnitId = h.HandlingUnitId ORDER BY p.LabelPrintId DESC) lp
WHERE lot.ReceivedQty < lot.IssuedQty
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentReceiptLine x WHERE x.ComponentLotId = lot.ComponentLotId);
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_HuLifecycle
    @PurchaseOrderId bigint,
    @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR @SiteCode IS NULL
        THROW 62710,N'PurchaseOrderId và SiteCode là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder
                  WHERE PurchaseOrderId=@PurchaseOrderId AND SiteCode=@SiteCode)
        THROW 62711,N'PO không tồn tại trong Site được yêu cầu.',1;

    CREATE TABLE #Root
    (
        HandlingUnitId bigint NOT NULL PRIMARY KEY,
        ComponentLotId bigint NOT NULL,
        RootQr nvarchar(500) NOT NULL
    );
    INSERT #Root(HandlingUnitId,ComponentLotId,RootQr)
    SELECT DISTINCT h.HandlingUnitId,c.ComponentLotId,h.QrPayload
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    OUTER APPLY(SELECT TOP(1) t.OldQrPayload FROM MES.FVN_ComponentTagReissue t
                WHERE t.ComponentLotId=c.ComponentLotId ORDER BY t.TagReissueId) first_tag
    JOIN MES.FVN_HandlingUnit h ON h.QrPayload=COALESCE(first_tag.OldQrPayload,c.QrPayload) AND h.SiteCode=@SiteCode
    WHERE l.PurchaseOrderId=@PurchaseOrderId;

    CREATE TABLE #Edge
    (
        FromHandlingUnitId bigint NOT NULL,
        ToHandlingUnitId bigint NOT NULL,
        EdgeType varchar(24) NOT NULL,
        ReferenceId bigint NOT NULL,
        Quantity decimal(19,6) NULL
    );
    INSERT #Edge(FromHandlingUnitId,ToHandlingUnitId,EdgeType,ReferenceId,Quantity)
    SELECT a.SourceHandlingUnitId,a.ReceivedHandlingUnitId,'RECEIPT_SPLIT',a.AllocationId,a.ReceivedQty
    FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
    JOIN #Root r ON r.HandlingUnitId=a.SourceHandlingUnitId
    WHERE a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId;

    INSERT #Edge(FromHandlingUnitId,ToHandlingUnitId,EdgeType,ReferenceId,Quantity)
    SELECT DISTINCT src.HandlingUnitId,dst.HandlingUnitId,
           CASE WHEN op.OperationType='SPLIT' THEN 'HU_SPLIT' ELSE 'HU_MERGE' END,
           op.OperationId,dst.Quantity
    FROM MES.FVN_HandlingUnitOperation op
    JOIN MES.FVN_HandlingUnitOperationLine src
      ON src.OperationId=op.OperationId AND src.LineRole='SOURCE'
    JOIN MES.FVN_HandlingUnitOperationLine dst
      ON dst.OperationId=op.OperationId AND dst.LineRole='OUTPUT'
     AND dst.MaterialLotId=src.MaterialLotId AND dst.PartNo=src.PartNo
    WHERE op.OperationType IN('SPLIT','MERGE')
      AND src.HandlingUnitId<>dst.HandlingUnitId;

    INSERT #Edge(FromHandlingUnitId,ToHandlingUnitId,EdgeType,ReferenceId,Quantity)
    SELECT t.OldHandlingUnitId,t.NewHandlingUnitId,'TAG_REISSUE',t.TagReissueId,t.RemainingQty
    FROM MES.FVN_ComponentTagReissue t
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=t.ComponentLotId
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    WHERE l.PurchaseOrderId=@PurchaseOrderId;

    /* Expand descendants: original supplier HU -> receipt child -> later split/merge outputs. */
    CREATE TABLE #Hu(HandlingUnitId bigint NOT NULL PRIMARY KEY);
    ;WITH Reach AS
    (
        SELECT r.HandlingUnitId,CAST(0 AS int) AS Depth,
               CAST(N'/'+CONVERT(nvarchar(30),r.HandlingUnitId)+N'/' AS nvarchar(max)) AS Path
        FROM #Root r
        UNION ALL
        SELECT e.ToHandlingUnitId,x.Depth+1,
               CAST(x.Path+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/' AS nvarchar(max))
        FROM Reach x
        JOIN #Edge e ON e.FromHandlingUnitId=x.HandlingUnitId
        WHERE x.Depth<32
          AND CHARINDEX(N'/'+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/',x.Path)=0
    )
    INSERT #Hu(HandlingUnitId)
    SELECT DISTINCT HandlingUnitId FROM Reach
    OPTION(MAXRECURSION 100);

    CREATE TABLE #HuOrigin
    (
        HandlingUnitId bigint NOT NULL,
        ComponentLotId bigint NOT NULL,
        RootQr nvarchar(500) NOT NULL
    );
    ;WITH OriginReach AS
    (
        SELECT r.HandlingUnitId,r.ComponentLotId,r.RootQr,CAST(0 AS int) AS Depth,
               CAST(N'/'+CONVERT(nvarchar(30),r.HandlingUnitId)+N'/' AS nvarchar(max)) AS Path
        FROM #Root r
        UNION ALL
        SELECT e.ToHandlingUnitId,o.ComponentLotId,o.RootQr,o.Depth+1,
               CAST(o.Path+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/' AS nvarchar(max))
        FROM OriginReach o
        JOIN #Edge e ON e.FromHandlingUnitId=o.HandlingUnitId
        WHERE o.Depth<32
          AND CHARINDEX(N'/'+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/',o.Path)=0
    )
    INSERT #HuOrigin(HandlingUnitId,ComponentLotId,RootQr)
    SELECT DISTINCT HandlingUnitId,ComponentLotId,RootQr FROM OriginReach
    OPTION(MAXRECURSION 100);

    /* Result set 1: one row per physical HU, preserving source QR and parent lineage. */
    SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,
           CASE WHEN r.RootQr=h.QrPayload THEN N'HU GỐC - TEM GỬI NHÀ CUNG CẤP'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='TAG_REISSUE')
                     THEN N'TEM MỚI CHO PHẦN CÒN THIẾU'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='RECEIPT_SPLIT')
                     THEN N'HU NHẬN MỘT PHẦN'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='HU_SPLIT')
                     THEN N'HU ĐẦU RA TÁCH'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='HU_MERGE')
                     THEN N'HU ĐẦU RA GHÉP'
                ELSE N'HU LIÊN QUAN' END AS HuRole,
           r.RootQr AS SupplierOriginalQr,rootCount.RootCount AS SupplierOriginalQrCount,
           rootList.RootQrList AS SupplierOriginalQrList,
           parent.QrPayload AS ParentQr,
           c.PartNo,c.InternalLotNo,
           qty.PackedQty,
           h.HandlingUnitStatus,life.LifecycleState,life.StateChangedAtUtc,
           lastPrint.PrintPurpose AS LastPrintPurpose,lastPrint.PrintStatus AS LastPrintStatus,
           lastPrint.ReprintReason,lastPrint.PreviousLabelDisposition,
           lastPrint.RequestedAtUtc AS LastPrintRequestedAtUtc,
           lastReceipt.ReceiptNo,lastReceipt.ReceivedAtUtc,lastReceipt.SplitMode,
           lastReceipt.ReceivedQty,lastReceipt.RemainingAfterQty,
           lastReceipt.InventoryTransactionId,lastReceipt.TargetSlotId,
           lastReceipt.LocationDisplay,
           h.CreatedBy,h.CreatedAtUtc
    FROM #Hu x
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=x.HandlingUnitId
    OUTER APPLY(SELECT TOP(1) o.HandlingUnitId,o.RootQr
                FROM #HuOrigin o
                WHERE o.HandlingUnitId=h.HandlingUnitId
                ORDER BY CASE WHEN o.HandlingUnitId=h.HandlingUnitId AND o.RootQr=h.QrPayload THEN 0 ELSE 1 END,
                         o.ComponentLotId) r
    OUTER APPLY
    (
        SELECT COUNT(*) AS RootCount FROM #HuOrigin o
        WHERE o.HandlingUnitId=h.HandlingUnitId
    ) rootCount
    OUTER APPLY
    (
        SELECT STUFF
        (
            (
                SELECT N'; '+roots.RootQr
                FROM (SELECT DISTINCT o.RootQr FROM #HuOrigin o WHERE o.HandlingUnitId=h.HandlingUnitId) roots
                ORDER BY roots.RootQr
                FOR XML PATH(''),TYPE
            ).value('.','nvarchar(max)'),1,2,N''
        ) AS RootQrList
    ) rootList
    OUTER APPLY
    (
        SELECT TOP(1) ph.QrPayload
        FROM #Edge e JOIN MES.FVN_HandlingUnit ph ON ph.HandlingUnitId=e.FromHandlingUnitId
        WHERE e.ToHandlingUnitId=h.HandlingUnitId
        ORDER BY e.ReferenceId DESC
    ) parent
    OUTER APPLY
    (
        SELECT TOP(1) hc.PartNo,hc.InternalLotNo
        FROM MES.FVN_HandlingUnitContent hc
        WHERE hc.HandlingUnitId=h.HandlingUnitId
        ORDER BY hc.HandlingUnitContentId
    ) c
    OUTER APPLY(SELECT SUM(hc.PackedQty) AS PackedQty
                FROM MES.FVN_HandlingUnitContent hc WHERE hc.HandlingUnitId=h.HandlingUnitId) qty
    LEFT JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=h.HandlingUnitId
    OUTER APPLY
    (
        SELECT TOP(1) p.PrintPurpose,p.PrintStatus,p.ReprintReason,p.PreviousLabelDisposition,p.RequestedAtUtc
        FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.HandlingUnitId=h.HandlingUnitId
        ORDER BY p.LabelPrintId DESC
    ) lastPrint
    OUTER APPLY
    (
        SELECT TOP(1) r.ReceiptNo,rl.ReceivedAtUtc,a.SplitMode,a.ReceivedQty,a.RemainingAfterQty,
               rl.InventoryTransactionId,rl.TargetSlotId,
               COALESCE(CONCAT(w.Name,N' / ',rk.RackName,N' / Slot ',sl.SlotNumber,N' / ',sm.LocationNo),N'CHƯA MAP VỊ TRÍ') AS LocationDisplay
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
        JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
        LEFT JOIN dbo.FVN_Slot sl ON sl.SiteCode=r.SiteCode AND sl.SlotId=rl.TargetSlotId
        LEFT JOIN dbo.FVN_Rack rk ON rk.SiteCode=sl.SiteCode AND rk.RackId=sl.RackId
        LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
        LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=sl.SiteCode AND sm.SlotId=sl.SlotId
             AND sm.IsPrimary=1 AND sm.IsActive=1
        WHERE a.SourceHandlingUnitId=h.HandlingUnitId
           OR a.ReceivedHandlingUnitId=h.HandlingUnitId
        ORDER BY rl.ReceivedAtUtc DESC,rl.ComponentReceiptLineId DESC
    ) lastReceipt
    ORDER BY CASE WHEN r.RootQr IS NULL THEN 1 ELSE 0 END,h.HandlingUnitId;

    /* Result set 2: immutable lifecycle, label-print, receipt-allocation and split/merge evidence. */
    SELECT e.EventAtUtc,e.EventType,e.QrPayload,e.RelatedQrPayload,
           e.FromState,e.ToState,e.QuantityBefore,e.QuantityAfter,
           e.DocumentNo,e.ActorCode,e.Reason,e.PrintStatus,e.PrinterName,
           e.WorkstationName,e.InventoryTransactionId,e.LocationDisplay
    FROM
    (
        SELECT ev.OccurredAtUtc AS EventAtUtc,ev.EventType,
               hu.QrPayload,NULL AS RelatedQrPayload,ev.FromState,ev.ToState,
               ev.QuantityBefore,ev.QuantityAfter,
               CONCAT(COALESCE(ev.SourceDocumentType,N'HU'),N'#',COALESCE(CONVERT(nvarchar(30),ev.SourceDocumentId),N'')) AS DocumentNo,
               ev.ActorCode,CAST(NULL AS nvarchar(500)) AS Reason,
               CAST(NULL AS varchar(12)) AS PrintStatus,CAST(NULL AS nvarchar(128)) AS PrinterName,
               CAST(NULL AS nvarchar(128)) AS WorkstationName,CAST(NULL AS bigint) AS InventoryTransactionId,
               CAST(NULL AS nvarchar(500)) AS LocationDisplay
        FROM MES.FVN_HandlingUnitLifecycleEvent ev
        JOIN #Hu x ON x.HandlingUnitId=ev.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ev.HandlingUnitId

        UNION ALL

        SELECT COALESCE(p.PrintedAtUtc,p.RequestedAtUtc),
               CASE WHEN p.PrintPurpose='ORIGINAL' THEN N'IN TEM ORIGINAL' ELSE N'IN LẠI TEM' END,
               hu.QrPayload,NULL,NULL,NULL,NULL,NULL,
               CONCAT(N'LABEL_PRINT#',p.LabelPrintId),p.RequestedBy,
               CONCAT(N'Lý do=',COALESCE(p.ReprintReason,N'∅'),N'; xử lý tem cũ=',COALESCE(p.PreviousLabelDisposition,N'∅'),
                      CASE WHEN p.FailureReason IS NULL THEN N'' ELSE CONCAT(N'; lỗi=',p.FailureReason) END),
               p.PrintStatus,p.PrinterName,p.WorkstationName,NULL,NULL
        FROM MES.FVN_HandlingUnitLabelPrint p
        JOIN #Hu x ON x.HandlingUnitId=p.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId

        UNION ALL

        SELECT a.CreatedAtUtc,
               CASE a.SplitMode WHEN 'FULL' THEN N'NHẬN ĐỦ HU GỐC'
                    WHEN 'FINAL' THEN N'NHẬN PHẦN CUỐI HU GỐC'
                    ELSE N'NHẬN MỘT PHẦN - TẠO HU CON' END,
               received.QrPayload,source.QrPayload,NULL,N'IN_STOCK',
               a.RemainingBeforeQty,a.RemainingAfterQty,r.ReceiptNo,a.CreatedBy,
               CONCAT(N'SL nhận=',CONVERT(nvarchar(40),a.ReceivedQty),N'; chế độ=',a.SplitMode,
                      N'; LabelPrintId=',COALESCE(CONVERT(nvarchar(30),a.LabelPrintId),N'∅'),
                      N'; lịch giao=',COALESCE(CONVERT(nvarchar(20),ds.ScheduleNo),N'NGOÀI LỊCH')),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               rl.InventoryTransactionId,
               COALESCE(CONCAT(w.Name,N' / ',rk.RackName,N' / Slot ',sl.SlotNumber,N' / ',sm.LocationNo),N'CHƯA MAP VỊ TRÍ')
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        JOIN #Hu x ON x.HandlingUnitId=a.ReceivedHandlingUnitId
        JOIN MES.FVN_HandlingUnit source ON source.HandlingUnitId=a.SourceHandlingUnitId
        JOIN MES.FVN_HandlingUnit received ON received.HandlingUnitId=a.ReceivedHandlingUnitId
        JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
        JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
        LEFT JOIN MES.FVN_ComponentPoDeliverySchedule ds ON ds.DeliveryScheduleId=rl.DeliveryScheduleId
        LEFT JOIN dbo.FVN_Slot sl ON sl.SiteCode=r.SiteCode AND sl.SlotId=rl.TargetSlotId
        LEFT JOIN dbo.FVN_Rack rk ON rk.SiteCode=sl.SiteCode AND rk.RackId=sl.RackId
        LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
        LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=sl.SiteCode AND sm.SlotId=sl.SlotId
             AND sm.IsPrimary=1 AND sm.IsActive=1

        UNION ALL

        SELECT op.PostedAtUtc,
               CONCAT(N'HU ',op.OperationType,N' / ',ln.LineRole),
               hu.QrPayload,peer.QrPayload,NULL,
               CASE WHEN ln.LineRole='SOURCE' THEN N'RETIRED' ELSE N'IN_STOCK' END,
               ln.Quantity,CASE WHEN ln.LineRole='SOURCE' THEN 0 ELSE ln.Quantity END,
               CONCAT(N'HU_OPERATION#',op.OperationId),COALESCE(op.PostedBy,op.CreatedBy),
               CONCAT(COALESCE(op.Reason,N''),N'; trạng thái chứng từ=',op.OperationStatus),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               NULL,NULL
        FROM MES.FVN_HandlingUnitOperation op
        JOIN MES.FVN_HandlingUnitOperationLine ln ON ln.OperationId=op.OperationId
        JOIN #Hu x ON x.HandlingUnitId=ln.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ln.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) otherHu.QrPayload
            FROM MES.FVN_HandlingUnitOperationLine otherLine
            JOIN MES.FVN_HandlingUnit otherHu ON otherHu.HandlingUnitId=otherLine.HandlingUnitId
            WHERE otherLine.OperationId=op.OperationId AND otherLine.HandlingUnitId<>ln.HandlingUnitId
            ORDER BY otherLine.[LineNo]
        ) peer
        WHERE op.OperationStatus IN('POSTED','CANCELLED')

        UNION ALL

        /* Supplier return/replacement is linked at MaterialLot level, not directly to a physical HU.
           Keep that distinction explicit in the event text; never present the lot quantity as an HU transaction. */
        SELECT v.EventAtUtc,
               CASE v.LinkRole WHEN 'ORIGINAL' THEN N'LOT-LEVEL - TRẢ LOT CHO NHÀ CUNG CẤP'
                    WHEN 'REPLACEMENT' THEN N'LOT-LEVEL - LOT GIAO BÙ'
                    ELSE N'LOT-LEVEL - LOT GIAO BÙ CHƯA PHÂN BỔ' END,
               hu.QrPayload,NULL,NULL,NULL,v.Quantity,v.Quantity,
               CONCAT(N'NG_RETURN#',COALESCE(CONVERT(nvarchar(30),v.NgReturnId),N'∅'),
                      N'/LINE#',COALESCE(CONVERT(nvarchar(30),v.NgReturnLineId),N'∅'),
                      N'/ALLOC#',COALESCE(CONVERT(nvarchar(30),v.AllocationId),N'∅')),
               NULL,
               CONCAT(N'Thông tin cấp LOT, chưa có phân bổ vật lý theo HU; vai trò=',v.LinkRole,
                      N'; độ tin cậy liên kết LOT=',v.LinkConfidence,
                      N'; LOT=',v.LotNo,N'; NCC=',COALESCE(v.SupplierCode,N''),
                      N'; phiếu giao bù=',COALESCE(v.DeliveryNoteNo,N'')),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               CAST(NULL AS bigint),CAST(NULL AS nvarchar(500))
        FROM MES.vw_FVN_ComponentSupplierReplacementLink v
        JOIN MES.FVN_HandlingUnitContent hc
          ON hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo
        JOIN #Hu x ON x.HandlingUnitId=hc.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=hc.HandlingUnitId
    ) e
    ORDER BY e.EventAtUtc DESC,e.EventType,e.QrPayload;

    /* Result set 3: many-to-many mapping for merge outputs with more than one supplier-label root. */
    SELECT o.HandlingUnitId,hu.QrPayload AS CurrentQrPayload,
           o.ComponentLotId,o.RootQr AS SupplierOriginalQr
    FROM #HuOrigin o
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=o.HandlingUnitId
    ORDER BY o.RootQr,o.HandlingUnitId,o.ComponentLotId;
END;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='338')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('338',N'Partial component receipt re-tags both received and outstanding portions');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
