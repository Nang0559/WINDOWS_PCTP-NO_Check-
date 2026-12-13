/*
 Migration 300: Phase 1 operational closure for Handling Units.
 - Preserve one PartNo + one MaterialLot per HU until every legacy reader is upgraded.
 - Add idempotent SPLIT/MERGE draft, line, output-HU issuance and cancel APIs.
 - Keep generated HU QR immutable; cancelled draft outputs become VOID and QR is never reused.
 - Bind posted component receipt / issue / consumption / delivery events to HU lifecycle.
 - Enforce whole-HU issue and whole-HU consumption: split first for partial quantities.
 - Add Site+PartNo+MaterialLot reconciliation and an explicit Phase 1 activation gate.
 SQL Server 2016 compatible. No CREATE OR ALTER.
 Apply after 297, 298 and 299. No inventory balance is written by this migration.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60000,N'Migration 300 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
 THROW 60001,N'Cần áp dụng 297, 298 và 299 trước migration 300.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
 THROW 60002,N'Migration 300 đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NOT NULL
 THROW 60005,N'Migration 300 đã tạo một phần đối tượng; dừng để kiểm tra, không chạy lại mù.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentNgReturnLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
 THROW 60003,N'Thiếu bảng/procedure nền cho lifecycle receipt, issue, delivery hoặc inventory.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
 THROW 60004,N'Có HU nhiều LOT; phải xử lý dữ liệu trước khi khóa quy tắc một LOT/HU Giai đoạn 1.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    /* Explicit cancellation audit fields; existing rows remain valid. */
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledBy') IS NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation ADD CancelledBy nvarchar(128) NULL;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledAtUtc') IS NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation ADD CancelledAtUtc datetime2(3) NULL;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelReason') IS NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation ADD CancelReason nvarchar(400) NULL;

    /* Receipt may add quantity to the same component tem/HU; retain a same-state audit event. */
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                  WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK')
        INSERT MES.FVN_HandlingUnitLifecycleTransition(FromState,ToState,EventType)
        VALUES('IN_STOCK','IN_STOCK','RECEIVED_INTO_STOCK');

    CREATE TABLE MES.FVN_HandlingUnitPhase1Control
    (
        ControlId tinyint NOT NULL CONSTRAINT PK_FVN_HUPhase1Control PRIMARY KEY,
        PhaseStatus varchar(16) NOT NULL,
        CutoverAtUtc datetime2(3) NULL,
        CutoverBy nvarchar(128) NULL,
        Notes nvarchar(400) NULL,
        UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUPhase1Control_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_FVN_HUPhase1Control_Singleton CHECK(ControlId=1),
        CONSTRAINT CK_FVN_HUPhase1Control_Status CHECK(PhaseStatus IN('PREPARING','ACTIVE'))
    );
    INSERT MES.FVN_HandlingUnitPhase1Control(ControlId,PhaseStatus,Notes)
    VALUES(1,'PREPARING',N'Chưa kích hoạt cutover; chỉ kích hoạt sau khi diagnostics và nghiệp vụ được xác nhận.');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Every HU created after 293 receives a lifecycle row immediately; no post-cutover HU is untracked. */
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HandlingUnit_LifecycleBaseline;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_HandlingUnit_LifecycleBaseline
ON MES.FVN_HandlingUnit
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT MES.FVN_HandlingUnitLifecycle(HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
    SELECT i.HandlingUnitId,''CREATED'',i.CreatedAtUtc,
           COALESCE(NULLIF(LTRIM(RTRIM(i.CreatedBy)),N''''),N''M300-HU-CREATE'')
    FROM inserted i
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=i.HandlingUnitId);
    INSERT MES.FVN_HandlingUnitLifecycleEvent
        (HandlingUnitId,EventType,FromState,ToState,SourceDocumentType,SourceDocumentId,
         IdempotencyKey,ActorCode,OccurredAtUtc)
    SELECT i.HandlingUnitId,''HU_CREATED'',NULL,''CREATED'',N''HU_CREATE'',i.HandlingUnitId,
           N''M300-HU-CREATED-''+CONVERT(nvarchar(20),i.HandlingUnitId),
           COALESCE(NULLIF(LTRIM(RTRIM(i.CreatedBy)),N''''),N''M300-HU-CREATE''),i.CreatedAtUtc
    FROM inserted i
    WHERE NOT EXISTS
        (SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent e
         WHERE e.IdempotencyKey=N''M300-HU-CREATED-''+CONVERT(nvarchar(20),i.HandlingUnitId));

END;');
GO

/* Component receipt helper: bind the already-posted receipt line after the HU content is updated. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60053,N'Helper phải chạy trong transaction nhận linh kiện.',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 60054,N'ComponentLot, số lượng dương và Actor là bắt buộc.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @ReceiptLineId bigint,@HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),
            @Life varchar(24),@Lock int,@Key nvarchar(180);
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@Qr=c.QrPayload,
           @MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo
    FROM MES.FVN_ComponentLot c
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 60055,N'Không tìm thấy component tem.',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL THROW 60056,N'Component tem chưa liên kết MaterialLot.',1;
    IF LEN(@Qr)>120 THROW 60057,N'QR tem vượt giới hạn QR của HU.',1;
    SELECT TOP(1) @ReceiptLineId=ComponentReceiptLineId
    FROM MES.FVN_ComponentReceiptLine
    WHERE ComponentLotId=@ComponentLotId AND QrPayload=@Qr
      AND ReceivedQty=@Quantity AND InventoryTransactionId IS NOT NULL
    ORDER BY ComponentReceiptLineId DESC;
    IF @ReceiptLineId IS NULL THROW 60058,N'Không tìm thấy dòng receipt đã ghi sổ để gắn với HU.',1;

    DECLARE @Resource nvarchar(255)=N'FVN_TemHandlingUnit:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60059,N'Không khóa được component tem.',1;

    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;
    IF @HuId IS NULL
    BEGIN
        DECLARE @Code nvarchar(80)=LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@Code,@Qr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
        SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
    END
    ELSE
    BEGIN
        IF @HuSite<>@Site OR @HuStatus<>'SEALED'
            THROW 60060,N'HU tem hiện hữu không thuộc Site hoặc không ở trạng thái SEALED.',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=PackedQty+@Quantity,AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
        IF @@ROWCOUNT<>1 THROW 60061,N'HU tem hiện hữu chứa PartNo/LOT khác với component tem.',1;
    END;

    SET @Life=NULL;
    SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
    WHERE HandlingUnitId=@HuId;
    SET @Key=N'M300-CR-'+CONVERT(nvarchar(20),@ReceiptLineId)+N'-POST';
    IF @Life IN('CREATED','AWAITING_RECEIPT','IN_STOCK')
        EXEC MES.usp_FVN_HandlingUnit_Transition @HuId,'IN_STOCK','RECEIVED_INTO_STOCK',@Key,@Actor,
            NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId;
    ELSE IF @Life='LEGACY_UNCLASSIFIED'
        EXEC MES.usp_FVN_HandlingUnit_Transition @HuId,'IN_STOCK','STATUS_CORRECTED',@Key,@Actor,
            NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId;
    ELSE
        THROW 60062,N'HU tem không ở trạng thái có thể nhận hàng; cần đối soát lifecycle.',1;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create
    @SiteCode nvarchar(30),
    @OperationType varchar(12),
    @Reason nvarchar(400),
    @IdempotencyKey nvarchar(180),
    @ActorCode nvarchar(128),
    @OperationId bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @OperationId=NULL;
    SET @OperationId=NULL;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @OperationType=UPPER(NULLIF(LTRIM(RTRIM(@OperationType)),N''));
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @SiteCode IS NULL OR @OperationType IS NULL OR @OperationType NOT IN('SPLIT','MERGE') OR @IdempotencyKey IS NULL OR @ActorCode IS NULL
        THROW 60010,N'Site, SPLIT/MERGE, IdempotencyKey và ActorCode là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 60011,N'Site không tồn tại hoặc đã ngừng hoạt động.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @OperationId=OperationId
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;
        IF @OperationId IS NOT NULL
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation
                          WHERE OperationId=@OperationId AND SiteCode=@SiteCode AND OperationType=@OperationType
                            AND ISNULL(Reason,N'')=ISNULL(@Reason,N'') AND CreatedBy=@ActorCode)
                THROW 60012,N'IdempotencyKey đã được dùng cho chứng từ HU khác.',1;
            COMMIT;
            SELECT OperationId,OperationUid,SiteCode,OperationType,OperationStatus,Reason,CreatedBy,CreatedAtUtc
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        INSERT MES.FVN_HandlingUnitOperation
            (SiteCode,OperationType,OperationStatus,Reason,IdempotencyKey,CreatedBy)
        VALUES(@SiteCode,@OperationType,'DRAFT',@Reason,@IdempotencyKey,@ActorCode);
        SET @OperationId=CONVERT(bigint,SCOPE_IDENTITY());
        COMMIT;
        SELECT OperationId,OperationUid,SiteCode,OperationType,OperationStatus,Reason,CreatedBy,CreatedAtUtc
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine
    @OperationId bigint,@LineNo int,@LineRole varchar(8),@HandlingUnitId bigint,
    @MaterialLotId bigint,@PartNo nvarchar(100),@Quantity decimal(19,6),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @LineRole=UPPER(NULLIF(LTRIM(RTRIM(@LineRole)),N''));
    SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId<=0 OR @LineNo<=0 OR @LineRole NOT IN('SOURCE','OUTPUT')
       OR @HandlingUnitId<=0 OR @MaterialLotId<=0 OR @PartNo IS NULL OR @Quantity<=0 OR @ActorCode IS NULL
        THROW 60020,N'Thông tin dòng chứng từ HU không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@Status varchar(12),@HuSite nvarchar(30),@HuStatus varchar(16),
                @HuPart nvarchar(100),@HuLot bigint,@HuQty decimal(19,6),@Life varchar(24),@LotSite nvarchar(30),@LotPart nvarchar(100);
        SELECT @Site=SiteCode,@Status=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60021,N'Không tìm thấy chứng từ HU.',1;
        IF @Status<>'DRAFT' THROW 60022,N'Chỉ được thêm dòng khi chứng từ còn DRAFT.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                  WHERE OperationId=@OperationId AND LineNo=@LineNo)
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                          WHERE OperationId=@OperationId AND LineNo=@LineNo AND LineRole=@LineRole
                            AND HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId
                            AND PartNo=@PartNo AND Quantity=@Quantity)
                THROW 60023,N'LineNo đã được dùng cho dữ liệu khác.',1;
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo;
            RETURN;
        END;
        SELECT @HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus,@HuPart=c.PartNo,
               @HuLot=c.MaterialLotId,@HuQty=c.PackedQty,@Life=l.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@HandlingUnitId;
        SELECT @LotSite=SiteCode,@LotPart=PartNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId;
        IF @HuSite<>@Site OR @LotSite<>@Site OR @HuPart<>@PartNo OR @LotPart<>@PartNo OR @HuLot<>@MaterialLotId OR @HuQty<>@Quantity
            THROW 60024,N'Dòng phải khớp Site, PartNo, MaterialLot và toàn bộ số lượng của đúng một HU.',1;
        IF @HuStatus<>'SEALED'
            THROW 60025,N'HU nguồn/đầu ra phải SEALED trước khi đưa vào chứng từ.',1;
        IF @LineRole='SOURCE' AND ISNULL(@Life,'')<>'IN_STOCK'
            THROW 60026,N'HU nguồn phải ở lifecycle IN_STOCK; phải nhập kho trước khi tách/gộp.',1;
        IF @LineRole='OUTPUT' AND ISNULL(@Life,'')<>'CREATED'
            THROW 60027,N'HU đầu ra phải là HU mới ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,LineNo,LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity)
        VALUES(@OperationId,@LineNo,@LineRole,@HandlingUnitId,@MaterialLotId,@PartNo,@Quantity);
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput
    @OperationId bigint,@LineNo int,@MaterialLotId bigint,@Quantity decimal(19,6),
    @ActorCode nvarchar(128),@LabelTemplateCode nvarchar(80),@LabelTemplateVersion nvarchar(40),
    @HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(120) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @HandlingUnitId=NULL; SET @QrPayload=NULL;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    IF @OperationId<=0 OR @LineNo<=0 OR @MaterialLotId<=0 OR @Quantity<=0 OR @ActorCode IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
        THROW 60030,N'Thông tin tạo HU đầu ra không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@OpStatus varchar(12),@Part nvarchar(100),@LotSite nvarchar(30),
                @LotNo nvarchar(120),@LotType varchar(12),@BusinessCode nvarchar(120),
                @Uid uniqueidentifier,@ContainerCode nvarchar(80),@Life varchar(24),@PrintKey nvarchar(180);
        SELECT @Site=SiteCode,@OpStatus=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60031,N'Không tìm thấy chứng từ HU.',1;
        IF @OpStatus<>'DRAFT' THROW 60032,N'Chỉ tạo HU đầu ra cho chứng từ DRAFT.',1;
        SELECT @LotSite=SiteCode,@Part=PartNo,@LotNo=LotNo,@LotType=LotType
        FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
        IF @LotSite<>@Site OR @Part IS NULL THROW 60033,N'MaterialLot không thuộc Site của chứng từ.',1;
        IF @LotType='FG'
        BEGIN
            SELECT @BusinessCode=ProductionLotCode FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
            IF @BusinessCode IS NULL THROW 60034,N'FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.',1;
        END;
        SELECT @HandlingUnitId=l.HandlingUnitId,@QrPayload=h.QrPayload
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
        WHERE l.OperationId=@OperationId AND l.LineNo=@LineNo AND l.LineRole='OUTPUT'
          AND l.MaterialLotId=@MaterialLotId AND l.PartNo=@Part AND l.Quantity=@Quantity;
        IF @HandlingUnitId IS NOT NULL
        BEGIN
            COMMIT;
            SELECT @HandlingUnitId AS HandlingUnitId,@QrPayload AS QrPayload;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo)
            THROW 60035,N'LineNo đã tồn tại nhưng không khớp HU đầu ra yêu cầu.',1;
        SET @Uid=NEWID();
        SET @ContainerCode=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N'');
        SET @QrPayload=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Uid,@Site,@ContainerCode,@QrPayload,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
        SET @HandlingUnitId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HandlingUnitId,@MaterialLotId,@Part,@LotNo,@BusinessCode,@Quantity,@ActorCode);
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
        IF ISNULL(@Life,'')<>'CREATED'
            THROW 60036,N'HU mới phải được trigger baseline ghi nhận ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,LineNo,LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity)
        VALUES(@OperationId,@LineNo,'OUTPUT',@HandlingUnitId,@MaterialLotId,@Part,@Quantity);
        SET @PrintKey=N'M300-HU-ORIGINAL-'+CONVERT(nvarchar(20),@OperationId)+N'-'+CONVERT(nvarchar(12),@LineNo);
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest
            @QrPayload=@QrPayload,@PrintPurpose='ORIGINAL',
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @CopyCount=1,@RequestedBy=@ActorCode,@IdempotencyKey=@PrintKey;
        COMMIT;
        SELECT @HandlingUnitId AS HandlingUnitId,@ContainerCode AS ContainerCode,@QrPayload AS QrPayload,
               @Part AS PartNo,@LotNo AS InternalLotNo,@Quantity AS PackedQty,'SEALED' AS HandlingUnitStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel
    @OperationId bigint,@ActorCode nvarchar(128),@CancelReason nvarchar(400)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @CancelReason=NULLIF(LTRIM(RTRIM(@CancelReason)),N'');
    IF @OperationId<=0 OR @ActorCode IS NULL OR @CancelReason IS NULL
        THROW 60040,N'OperationId, ActorCode và lý do hủy là bắt buộc.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(12),@Hu bigint,@Life varchar(24),@Key nvarchar(180);
        SELECT @Status=OperationStatus FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE OperationId=@OperationId;
        IF @Status IS NULL THROW 60041,N'Không tìm thấy chứng từ HU.',1;
        IF @Status='CANCELLED'
        BEGIN
            COMMIT;
            SELECT OperationId,OperationStatus,CancelledBy,CancelledAtUtc,CancelReason
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        IF @Status<>'DRAFT' THROW 60042,N'Chỉ được hủy chứng từ DRAFT; chứng từ POSTED là bất biến.',1;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT l.HandlingUnitId,ISNULL(s.LifecycleState,'')
            FROM MES.FVN_HandlingUnitOperationLine l
            LEFT JOIN MES.FVN_HandlingUnitLifecycle s ON s.HandlingUnitId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT';
        OPEN c;
        FETCH NEXT FROM c INTO @Hu,@Life;
        WHILE @@FETCH_STATUS=0
        BEGIN
            IF @Life='CREATED'
            BEGIN
                SET @Key=N'M300-HU-CANCEL-'+CONVERT(nvarchar(20),@OperationId)+N'-'+CONVERT(nvarchar(20),@Hu);
                EXEC MES.usp_FVN_HandlingUnit_Transition
                    @HandlingUnitId=@Hu,@ToState='VOID',@EventType='VOIDED',
                    @IdempotencyKey=@Key,@ActorCode=@ActorCode,@OperationId=@OperationId,
                    @SourceDocumentType=N'HU_OPERATION_CANCEL',@SourceDocumentId=@OperationId;
            END
            ELSE IF ISNULL(@Life,'')<>'VOID'
                THROW 60043,N'HU đầu ra của chứng từ DRAFT đã rời trạng thái CREATED; không thể hủy an toàn.',1;
            FETCH NEXT FROM c INTO @Hu,@Life;
        END;
        CLOSE c; DEALLOCATE c;
        UPDATE MES.FVN_HandlingUnitOperation
           SET OperationStatus='CANCELLED',CancelledBy=@ActorCode,CancelledAtUtc=SYSUTCDATETIME(),CancelReason=@CancelReason
        WHERE OperationId=@OperationId AND OperationStatus='DRAFT';
        IF @@ROWCOUNT<>1 THROW 60044,N'Chứng từ đã thay đổi đồng thời; không thể hủy.',1;
        COMMIT;
        SELECT OperationId,OperationStatus,CancelledBy,CancelledAtUtc,CancelReason
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','c')>=0 CLOSE c;
        IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* A posted component receipt is the stock-entry boundary for a component tem HU. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle
ON MES.FVN_ComponentReceiptLine
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId
        JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=i.ComponentLotId
        WHERE i.InventoryTransactionId IS NOT NULL
          AND (d.InventoryTransactionId IS NULL OR d.InventoryTransactionId<>i.InventoryTransactionId)
          AND i.ReceivedQty<cl.IssuedQty-cl.ReceivedQty
    )
        THROW 60051,N''Giai đoạn 1 chưa cho phép nhận một phần tem linh kiện trên cùng QR; không ghi nhận số lượng lẻ cho đến khi luồng receipt-split phát hành HU/QR riêng được triển khai.'',1;
END;');
GO

tion is enforced after the stock procedure writes its ledger event.
   A trigger failure rolls back the enclosing inventory transaction, so partial use must SPLIT first. */
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle
ON MES.FVN_HandlingUnitMaterialEvent
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT SUM(e.Quantity) FROM MES.FVN_HandlingUnitMaterialEvent e
                WHERE e.HandlingUnitId=i.HandlingUnitId AND e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP''))<>c.PackedQty
    )
        THROW 60060,N''Giai đoạn 1: phải tách HU trước; chỉ được xuất toàn bộ số lượng còn lại của HU sang WIP.'',1;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType=''NG_RETURN''
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT ISNULL(SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>0
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
    )
        THROW 60064,N''Giai đoạn 1: NG return phải trả toàn bộ HU đang ở WIP; nếu trả một phần phải tách HU trước.'',1;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType=''CONSUME_FROM_WIP''
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT ISNULL(SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'') THEN e.Quantity ELSE -e.Quantity END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>0
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
    )
        THROW 60061,N''Giai đoạn 1: phải tách HU trước; chỉ được tiêu hao toàn bộ số lượng WIP còn lại của HU.'',1;

    DECLARE @Hu bigint,@Event bigint,@Type varchar(24),@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.HandlingUnitId,i.HandlingUnitMaterialEventId,i.EventType,i.ActorCode
        FROM inserted i WHERE i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''CONSUME_FROM_WIP'',''NG_RETURN'');
    OPEN c;
    FETCH NEXT FROM c INTO @Hu,@Event,@Type,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        IF @Type IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
        BEGIN
            IF @Life=''IN_STOCK''
            BEGIN
                SET @Key=N''M300-ISSUE-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''RESERVED'',''RESERVED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-ISSUE-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''RESERVED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''RESERVED''
                THROW 60062,N''Chỉ HU IN_STOCK hoặc RESERVED mới được xuất vào WIP.'',1;
        END
        ELSE IF @Type=''NG_RETURN''
        BEGIN
            IF @Life=''RESERVED''
            BEGIN
                SET @Key=N''M300-NG-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''HOLD'',''HOLD'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-NG-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''HOLD'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''HOLD''
                THROW 60066,N''HU phải RESERVED trước khi chuyển trả NG vào HOLD.'',1;
        END
        ELSE
        BEGIN
            IF @Life=''RESERVED''
            BEGIN
                SET @Key=N''M300-CONSUME-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''CONSUMED'',''ISSUED_TO_PRODUCTION'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-CONSUME-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''CONSUMED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''CONSUMED''
                THROW 60063,N''HU phải RESERVED trước khi tiêu hao; cần phân loại WIP lịch sử trước.'',1;
        END;
        FETCH NEXT FROM c INTO @Hu,@Event,@Type,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* Delivery allocation is the authoritative shipment boundary; lifecycle and physical status stay in one transaction. */
IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle
ON MES.FVN_DeliveryAllocation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Scan bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT s.DeliveryScanId,s.HandlingUnitId,N''MES-DELIVERY''
        FROM inserted i
        JOIN deleted d ON d.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        WHERE i.AllocationStatus=''POSTED'' AND ISNULL(d.AllocationStatus,'''')<>''POSTED''
          AND s.HandlingUnitId IS NOT NULL;
    OPEN c;
    FETCH NEXT FROM c INTO @Scan,@Hu,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        SET @Key=N''M300-SHIP-''+CONVERT(nvarchar(20),@Scan)+N''-''+CONVERT(nvarchar(20),@Hu);
        IF @Life IN(''IN_STOCK'',''RESERVED'')
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''SHIPPED'',''SHIPPED'',@Key,@Actor,
                NULL,NULL,N''DELIVERY_SCAN'',@Scan;
        ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''SHIPPED'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''DELIVERY_SCAN'',@Scan;
        ELSE IF ISNULL(@Life,'''')<>''SHIPPED''
            THROW 60070,N''Chỉ HU IN_STOCK/RESERVED mới được xuất hàng; HU chưa phân loại phải được đối soát.'',1;
        FETCH NEXT FROM c INTO @Scan,@Hu,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* Extend objective legacy evidence with posted component receipts and HU WIP attribution. */
ALTER VIEW MES.vw_FVN_HandlingUnitLegacyEvidence
AS
WITH cq AS
(
    SELECT HandlingUnitId,SUM(PackedQty) AS ContentQty
    FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId
),
cr AS
(
    SELECT SiteCode,QrPayload,SUM(ReceivedQty) AS ReceiptQty
    FROM MES.FVN_ComponentReceiptLine
    WHERE InventoryTransactionId IS NOT NULL
    GROUP BY SiteCode,QrPayload
),
we AS
(
    SELECT HandlingUnitId,
           SUM(CASE WHEN EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN Quantity ELSE 0 END) AS WipIssuedQty,
           SUM(CASE WHEN EventType='CONSUME_FROM_WIP' THEN Quantity ELSE 0 END) AS WipConsumedQty,
           SUM(CASE WHEN EventType='NG_RETURN' THEN Quantity ELSE 0 END) AS WipReturnedQty
    FROM MES.FVN_HandlingUnitMaterialEvent
    GROUP BY HandlingUnitId
),
fg AS
(
    SELECT ct.HandlingUnitId,ct.CartonId,v.PackageStatus,d.Status AS DistributionStatus,
           ISNULL((SELECT SUM(r.Qty) FROM MES.FVN_ProductionOutputReceipt r
                   WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='POSTED'),0) AS PostedQty,
           (SELECT COUNT(*) FROM MES.FVN_ProductionOutputReceipt r
            WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='PENDING') AS PendingCount
    FROM MES.FVN_ProductionOutputCarton ct
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
),
x AS
(
    SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
           ISNULL(cq.ContentQty,0) AS ContentQty,cr.ReceiptQty,
           ISNULL(we.WipIssuedQty,0) AS WipIssuedQty,ISNULL(we.WipConsumedQty,0) AS WipConsumedQty,ISNULL(we.WipReturnedQty,0) AS WipReturnedQty,
           CASE
             WHEN h.HandlingUnitStatus='VOID' THEN 'VOID'
             WHEN h.HandlingUnitStatus='SHIPPED' THEN 'SHIPPED'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND ISNULL(we.WipIssuedQty,0)=0 THEN 'IN_STOCK'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipReturnedQty=ISNULL(cq.ContentQty,0) THEN 'HOLD'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipConsumedQty=ISNULL(cq.ContentQty,0) THEN 'CONSUMED'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipConsumedQty<we.WipIssuedQty THEN 'RESERVED'
             WHEN fg.CartonId IS NOT NULL
                  AND fg.PostedQty>=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND h.HandlingUnitStatus='SEALED' THEN 'IN_STOCK'
             WHEN fg.CartonId IS NOT NULL AND fg.PostedQty=0 AND fg.PendingCount=0
                  AND fg.PackageStatus<>'CANCELLED' AND fg.DistributionStatus='RECORDED'
                  AND h.HandlingUnitStatus='SEALED' THEN 'AWAITING_RECEIPT'
             ELSE NULL
           END AS SuggestedState,
           CASE WHEN h.HandlingUnitStatus IN('VOID','SHIPPED') THEN 'HU_STATUS'
                WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0 THEN 'COMPONENT_RECEIPT_AND_WIP_LEDGER'
                WHEN fg.CartonId IS NOT NULL THEN 'FG_RECEIPT_LEDGER' ELSE 'NONE' END AS EvidenceSource
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitLifecycle lc
      ON lc.HandlingUnitId=h.HandlingUnitId AND lc.LifecycleState='LEGACY_UNCLASSIFIED'
    LEFT JOIN cq ON cq.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN cr ON cr.SiteCode=h.SiteCode AND cr.QrPayload=h.QrPayload
    LEFT JOIN we ON we.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN fg ON fg.HandlingUnitId=h.HandlingUnitId
)
SELECT HandlingUnitId,SiteCode,ContainerCode,QrPayload,HandlingUnitStatus,ContentQty,
       SuggestedState,EvidenceSource,
       CASE WHEN SuggestedState IS NULL THEN 'NEEDS_REVIEW' ELSE 'CERTAIN' END AS Confidence
FROM x;
GO

/* A posted FG receipt activates the same HU QR; partial carton receipt must be split to a new HU first. */
IF OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle
ON MES.FVN_ProductionOutputReceipt
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND ISNULL(d.ReceiptStatus,'''')<>''POSTED'' AND i.Qty<>c.PackedQty
    )
        THROW 60055,N''Giai đoạn 1: phải tách carton thành HU/QR riêng trước khi nhập một phần số lượng.'',1;
    DECLARE @Receipt bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ReceiptId,ct.HandlingUnitId,
               COALESCE(NULLIF(i.PostedBy,N''''),NULLIF(i.CreatedBy,N''''),N''MES-FG-RECEIPT'')
        FROM inserted i
        JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND (ISNULL(d.ReceiptStatus,'''')<>''POSTED'' OR d.InventoryTransactionId IS NULL);
    OPEN c;
    FETCH NEXT FROM c INTO @Receipt,@Hu,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        IF @Life IS NULL
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-BASE'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''AWAITING_RECEIPT'',''HU_CREATED'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
            SET @Life=''AWAITING_RECEIPT'';
        END
        IF @Life=''LEGACY_UNCLASSIFIED''
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-CLASSIFY'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
        END
        ELSE IF @Life IN(''AWAITING_RECEIPT'',''CREATED'',''IN_STOCK'')
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-POSTED'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RECEIVED_INTO_STOCK'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
        END
        ELSE IF ISNULL(@Life,'''')<>''LEGACY_UNCLASSIFIED''
            THROW 60056,N''Không thể nhập FG vào HU đã RESERVED/CONSUMED/SHIPPED/VOID/RETIRED/HOLD.'',1;
        FETCH NEXT FROM c INTO @Receipt,@Hu,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* NG return moves the same HU into HOLD; RELEASE restores the same HU/QR, other dispositions retire it as VOID. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle
ON MES.FVN_ComponentNgReturnLine
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Line bigint,@Hu bigint,@Disposition varchar(16),@Actor nvarchar(128),@Life varchar(24),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.NgReturnLineId,i.HandlingUnitId,i.Disposition,
               COALESCE(NULLIF(i.DispositionBy,N''''),N''MES-NG-DISPOSITION'')
        FROM inserted i
        JOIN deleted d ON d.NgReturnLineId=i.NgReturnLineId
        WHERE i.Disposition IS NOT NULL AND ISNULL(d.Disposition,'''')<>i.Disposition;
    OPEN c;
    FETCH NEXT FROM c INTO @Line,@Hu,@Disposition,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        SET @Key=N''M300-NG-DISP-''+CONVERT(nvarchar(20),@Line)+N''-''+@Disposition;
        IF @Disposition=''RELEASE'' AND @Life=''HOLD''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RELEASED_FROM_HOLD'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line;
        ELSE IF @Disposition IN(''SCRAP'',''RETURN_SUPPLIER'') AND @Life=''HOLD''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''VOID'',''VOIDED'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line;
        ELSE IF ISNULL(@Life,'''') NOT IN(''IN_STOCK'',''VOID'')
            THROW 60065,N''HU NG phải ở HOLD trước khi xử lý disposition; cần đối soát lifecycle.'',1;
        FETCH NEXT FROM c INTO @Line,@Hu,@Disposition,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* NG_RETURN is a separate WIP reversal, not production consumption. Keep it visible in the HU balance. */
ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
       c.PartNo,c.MaterialLotId,ml.LotNo AS LotNo,c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)
                       -ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
            THEN x.OpeningWipQty+x.IssuedToWipQty-x.ConsumedQty-x.NgReturnedQty ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
            THEN c.PackedQty-x.OpeningWipQty-x.IssuedToWipQty ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
           THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'SPLIT_IN_USE' ELSE 'SPLIT_PART_WIP' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0 THEN 'PART_AVAILABLE'
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN 'NG_RETURNED'
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
           THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'WIP_IN_USE' ELSE 'WIP_AVAILABLE' END
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'CONSUMED'
         ELSE 'NOT_ISSUED' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
    SELECT SUM(CASE WHEN e.EventType='OPENING_WIP' THEN e.Quantity ELSE 0 END) AS OpeningWipQty,
           SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE') THEN e.Quantity ELSE 0 END) AS IssuedToWipQty,
           SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) AS ConsumedQty,
           SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) AS NgReturnedQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId=h.HandlingUnitId
) x;
GO

/* Common reconciliation: component and FG cartons are both grouped by canonical Site+Part+MaterialLot. */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation
AS
WITH hu AS
(
    SELECT h.SiteCode,c.PartNo,c.MaterialLotId,
           COUNT(DISTINCT CASE WHEN l.LifecycleState IN('IN_STOCK','RESERVED','HOLD') THEN h.HandlingUnitId END) AS ActiveHandlingUnitCount,
           SUM(CASE WHEN l.LifecycleState IN('IN_STOCK','RESERVED','HOLD')
                    THEN c.PackedQty ELSE CONVERT(decimal(19,6),0) END) AS HandlingUnitQty,
           SUM(CASE WHEN ISNULL(l.LifecycleState,'LEGACY_UNCLASSIFIED')='LEGACY_UNCLASSIFIED'
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS UnclassifiedHandlingUnitCount
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
    GROUP BY h.SiteCode,c.PartNo,c.MaterialLotId
),
inv AS
(
    SELECT SiteCode,PartNo,MaterialLotId,
           SUM(OnHandQty) AS CanonicalOnHandQty,
           SUM(ReservedQty) AS CanonicalReservedQty,
           SUM(OnHandQty-ReservedQty) AS CanonicalAvailableQty
    FROM MES.FVN_InventoryBalance
    GROUP BY SiteCode,PartNo,MaterialLotId
)
SELECT COALESCE(h.SiteCode,i.SiteCode) AS SiteCode,
       COALESCE(h.PartNo,i.PartNo) AS PartNo,
       COALESCE(h.MaterialLotId,i.MaterialLotId) AS MaterialLotId,
       ISNULL(h.ActiveHandlingUnitCount,0) AS ActiveHandlingUnitCount,
       CONVERT(decimal(19,6),ISNULL(h.HandlingUnitQty,0)) AS HandlingUnitQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalOnHandQty,0)) AS CanonicalOnHandQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalReservedQty,0)) AS CanonicalReservedQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalAvailableQty,0)) AS CanonicalAvailableQty,
       CONVERT(decimal(19,6),ISNULL(h.HandlingUnitQty,0)-ISNULL(i.CanonicalOnHandQty,0)) AS VarianceQty,
       ISNULL(h.UnclassifiedHandlingUnitCount,0) AS UnclassifiedHandlingUnitCount
FROM hu h
FULL OUTER JOIN inv i ON i.SiteCode=h.SiteCode AND i.PartNo=h.PartNo AND i.MaterialLotId=h.MaterialLotId;
GO

IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitPhase1Readiness AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitPhase1Readiness
AS
SELECT c.PhaseStatus,c.CutoverAtUtc,c.CutoverBy,c.Notes,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnit h
        WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId)) AS MissingLifecycleCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED') AS UnclassifiedHuCount,
       (SELECT COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) q) AS MultiLotHuGroups,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT') AS DraftOperationCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED') AS PendingLabelPrintCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN') AS LegacySplitMergeOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN') AS LegacyComponentCombineOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN') AS LegacyFgCombineOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLot WHERE ReceivedQty>0 AND ReceivedQty<IssuedQty)
        + (SELECT COUNT_BIG(*) FROM (SELECT ComponentLotId FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1) q) AS PartialComponentLotReceiptCount
FROM MES.FVN_HandlingUnitPhase1Control c WHERE c.ControlId=1;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate
    @ActorCode nvarchar(128),@Notes nvarchar(400)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @ActorCode IS NULL THROW 60080,N'ActorCode là bắt buộc để kích hoạt cutover.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WITH(UPDLOCK,HOLDLOCK)
                  WHERE ControlId=1 AND PhaseStatus='ACTIVE')
        BEGIN
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h
                  WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId))
            THROW 60081,N'Còn HU chưa có lifecycle row.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
            THROW 60082,N'Còn HU LEGACY_UNCLASSIFIED; phải đối soát và phân loại trước cutover.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
            THROW 60083,N'Còn HU nhiều LOT; Phase 1 yêu cầu một LOT trên mỗi HU.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT')
            THROW 60084,N'Còn chứng từ HU DRAFT chưa POST/CANCEL.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED')
            THROW 60085,N'Còn yêu cầu in tem chưa hoàn tất.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN')
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN')
           OR EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE Status='OPEN')
            THROW 60086,N'Còn chứng từ tách/gộp kiểu cũ đang OPEN.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h
                  JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                  WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
                    AND h.HandlingUnitStatus='SEALED')
            THROW 60087,N'Còn HU terminal/HOLD nhưng physical status vẫn SEALED.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE ReceivedQty>0 AND ReceivedQty<IssuedQty)
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1)
            THROW 60088,N'Còn tem linh kiện nhận nhiều đợt/nhận một phần chưa được tách thành HU/QR riêng; phải đối soát trước cutover.',1;
        EXEC MES.usp_FVN_HandlingUnit_SetLegacyTransformMode @Mode='BLOCK',@ActorCode=@ActorCode;
        UPDATE MES.FVN_HandlingUnitPhase1Control
           SET PhaseStatus='ACTIVE',CutoverAtUtc=SYSUTCDATETIME(),CutoverBy=@ActorCode,
               Notes=@Notes,UpdatedAtUtc=SYSUTCDATETIME()
        WHERE ControlId=1 AND PhaseStatus='PREPARING';
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NULL
 THROW 60090,N'Thiếu đối tượng sau khi cài migration 300.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('300',N'Phase 1 HU APIs, single-lot safety, lifecycle integrations, reconciliation and cutover gate');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO

GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create
    @SiteCode nvarchar(30),
    @OperationType varchar(12),
    @Reason nvarchar(400),
    @IdempotencyKey nvarchar(180),
    @ActorCode nvarchar(128),
    @OperationId bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @OperationId=NULL;
    SET @OperationId=NULL;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @OperationType=UPPER(NULLIF(LTRIM(RTRIM(@OperationType)),N''));
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @SiteCode IS NULL OR @OperationType IS NULL OR @OperationType NOT IN('SPLIT','MERGE') OR @IdempotencyKey IS NULL OR @ActorCode IS NULL
        THROW 60010,N'Site, SPLIT/MERGE, IdempotencyKey và ActorCode là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 60011,N'Site không tồn tại hoặc đã ngừng hoạt động.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @OperationId=OperationId
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;
        IF @OperationId IS NOT NULL
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation
                          WHERE OperationId=@OperationId AND SiteCode=@SiteCode AND OperationType=@OperationType
                            AND ISNULL(Reason,N'')=ISNULL(@Reason,N'') AND CreatedBy=@ActorCode)
                THROW 60012,N'IdempotencyKey đã được dùng cho chứng từ HU khác.',1;
            COMMIT;
            SELECT OperationId,OperationUid,SiteCode,OperationType,OperationStatus,Reason,CreatedBy,CreatedAtUtc
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        INSERT MES.FVN_HandlingUnitOperation
            (SiteCode,OperationType,OperationStatus,Reason,IdempotencyKey,CreatedBy)
        VALUES(@SiteCode,@OperationType,'DRAFT',@Reason,@IdempotencyKey,@ActorCode);
        SET @OperationId=CONVERT(bigint,SCOPE_IDENTITY());
        COMMIT;
        SELECT OperationId,OperationUid,SiteCode,OperationType,OperationStatus,Reason,CreatedBy,CreatedAtUtc
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine
    @OperationId bigint,@LineNo int,@LineRole varchar(8),@HandlingUnitId bigint,
    @MaterialLotId bigint,@PartNo nvarchar(100),@Quantity decimal(19,6),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @LineRole=UPPER(NULLIF(LTRIM(RTRIM(@LineRole)),N''));
    SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId<=0 OR @LineNo<=0 OR @LineRole NOT IN('SOURCE','OUTPUT')
       OR @HandlingUnitId<=0 OR @MaterialLotId<=0 OR @PartNo IS NULL OR @Quantity<=0 OR @ActorCode IS NULL
        THROW 60020,N'Thông tin dòng chứng từ HU không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@Status varchar(12),@HuSite nvarchar(30),@HuStatus varchar(16),
                @HuPart nvarchar(100),@HuLot bigint,@HuQty decimal(19,6),@Life varchar(24),@LotSite nvarchar(30),@LotPart nvarchar(100);
        SELECT @Site=SiteCode,@Status=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60021,N'Không tìm thấy chứng từ HU.',1;
        IF @Status<>'DRAFT' THROW 60022,N'Chỉ được thêm dòng khi chứng từ còn DRAFT.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                  WHERE OperationId=@OperationId AND LineNo=@LineNo)
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                          WHERE OperationId=@OperationId AND LineNo=@LineNo AND LineRole=@LineRole
                            AND HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId
                            AND PartNo=@PartNo AND Quantity=@Quantity)
                THROW 60023,N'LineNo đã được dùng cho dữ liệu khác.',1;
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo;
            RETURN;
        END;
        SELECT @HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus,@HuPart=c.PartNo,
               @HuLot=c.MaterialLotId,@HuQty=c.PackedQty,@Life=l.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@HandlingUnitId;
        SELECT @LotSite=SiteCode,@LotPart=PartNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId;
        IF @HuSite<>@Site OR @LotSite<>@Site OR @HuPart<>@PartNo OR @LotPart<>@PartNo OR @HuLot<>@MaterialLotId OR @HuQty<>@Quantity
            THROW 60024,N'Dòng phải khớp Site, PartNo, MaterialLot và toàn bộ số lượng của đúng một HU.',1;
        IF @HuStatus<>'SEALED'
            THROW 60025,N'HU nguồn/đầu ra phải SEALED trước khi đưa vào chứng từ.',1;
        IF @LineRole='SOURCE' AND ISNULL(@Life,'')<>'IN_STOCK'
            THROW 60026,N'HU nguồn phải ở lifecycle IN_STOCK; phải nhập kho trước khi tách/gộp.',1;
        IF @LineRole='OUTPUT' AND ISNULL(@Life,'')<>'CREATED'
            THROW 60027,N'HU đầu ra phải là HU mới ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,LineNo,LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity)
        VALUES(@OperationId,@LineNo,@LineRole,@HandlingUnitId,@MaterialLotId,@PartNo,@Quantity);
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput
    @OperationId bigint,@LineNo int,@MaterialLotId bigint,@Quantity decimal(19,6),
    @ActorCode nvarchar(128),@LabelTemplateCode nvarchar(80),@LabelTemplateVersion nvarchar(40),
    @HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(120) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @HandlingUnitId=NULL; SET @QrPayload=NULL;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    IF @OperationId<=0 OR @LineNo<=0 OR @MaterialLotId<=0 OR @Quantity<=0 OR @ActorCode IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
        THROW 60030,N'Thông tin tạo HU đầu ra không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@OpStatus varchar(12),@Part nvarchar(100),@LotSite nvarchar(30),
                @LotNo nvarchar(120),@LotType varchar(12),@BusinessCode nvarchar(120),
                @Uid uniqueidentifier,@ContainerCode nvarchar(80),@Life varchar(24),@PrintKey nvarchar(180);
        SELECT @Site=SiteCode,@OpStatus=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60031,N'Không tìm thấy chứng từ HU.',1;
        IF @OpStatus<>'DRAFT' THROW 60032,N'Chỉ tạo HU đầu ra cho chứng từ DRAFT.',1;
        SELECT @LotSite=SiteCode,@Part=PartNo,@LotNo=LotNo,@LotType=LotType
        FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
        IF @LotSite<>@Site OR @Part IS NULL THROW 60033,N'MaterialLot không thuộc Site của chứng từ.',1;
        IF @LotType='FG'
        BEGIN
            SELECT @BusinessCode=ProductionLotCode FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
            IF @BusinessCode IS NULL THROW 60034,N'FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.',1;
        END;
        SELECT @HandlingUnitId=l.HandlingUnitId,@QrPayload=h.QrPayload
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
        WHERE l.OperationId=@OperationId AND l.LineNo=@LineNo AND l.LineRole='OUTPUT'
          AND l.MaterialLotId=@MaterialLotId AND l.PartNo=@Part AND l.Quantity=@Quantity;
        IF @HandlingUnitId IS NOT NULL
        BEGIN
            COMMIT;
            SELECT @HandlingUnitId AS HandlingUnitId,@QrPayload AS QrPayload;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineNo=@LineNo)
            THROW 60035,N'LineNo đã tồn tại nhưng không khớp HU đầu ra yêu cầu.',1;
        SET @Uid=NEWID();
        SET @ContainerCode=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N'');
        SET @QrPayload=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Uid,@Site,@ContainerCode,@QrPayload,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
        SET @HandlingUnitId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HandlingUnitId,@MaterialLotId,@Part,@LotNo,@BusinessCode,@Quantity,@ActorCode);
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
        IF ISNULL(@Life,'')<>'CREATED'
            THROW 60036,N'HU mới phải được trigger baseline ghi nhận ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,LineNo,LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity)
        VALUES(@OperationId,@LineNo,'OUTPUT',@HandlingUnitId,@MaterialLotId,@Part,@Quantity);
        SET @PrintKey=N'M300-HU-ORIGINAL-'+CONVERT(nvarchar(20),@OperationId)+N'-'+CONVERT(nvarchar(12),@LineNo);
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest
            @QrPayload=@QrPayload,@PrintPurpose='ORIGINAL',
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @CopyCount=1,@RequestedBy=@ActorCode,@IdempotencyKey=@PrintKey;
        COMMIT;
        SELECT @HandlingUnitId AS HandlingUnitId,@ContainerCode AS ContainerCode,@QrPayload AS QrPayload,
               @Part AS PartNo,@LotNo AS InternalLotNo,@Quantity AS PackedQty,'SEALED' AS HandlingUnitStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel
    @OperationId bigint,@ActorCode nvarchar(128),@CancelReason nvarchar(400)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @CancelReason=NULLIF(LTRIM(RTRIM(@CancelReason)),N'');
    IF @OperationId<=0 OR @ActorCode IS NULL OR @CancelReason IS NULL
        THROW 60040,N'OperationId, ActorCode và lý do hủy là bắt buộc.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(12),@Hu bigint,@Life varchar(24),@Key nvarchar(180);
        SELECT @Status=OperationStatus FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE OperationId=@OperationId;
        IF @Status IS NULL THROW 60041,N'Không tìm thấy chứng từ HU.',1;
        IF @Status='CANCELLED'
        BEGIN
            COMMIT;
            SELECT OperationId,OperationStatus,CancelledBy,CancelledAtUtc,CancelReason
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        IF @Status<>'DRAFT' THROW 60042,N'Chỉ được hủy chứng từ DRAFT; chứng từ POSTED là bất biến.',1;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT l.HandlingUnitId,ISNULL(s.LifecycleState,'')
            FROM MES.FVN_HandlingUnitOperationLine l
            LEFT JOIN MES.FVN_HandlingUnitLifecycle s ON s.HandlingUnitId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT';
        OPEN c;
        FETCH NEXT FROM c INTO @Hu,@Life;
        WHILE @@FETCH_STATUS=0
        BEGIN
            IF @Life='CREATED'
            BEGIN
                SET @Key=N'M300-HU-CANCEL-'+CONVERT(nvarchar(20),@OperationId)+N'-'+CONVERT(nvarchar(20),@Hu);
                EXEC MES.usp_FVN_HandlingUnit_Transition
                    @HandlingUnitId=@Hu,@ToState='VOID',@EventType='VOIDED',
                    @IdempotencyKey=@Key,@ActorCode=@ActorCode,@OperationId=@OperationId,
                    @SourceDocumentType=N'HU_OPERATION_CANCEL',@SourceDocumentId=@OperationId;
            END
            ELSE IF ISNULL(@Life,'')<>'VOID'
                THROW 60043,N'HU đầu ra của chứng từ DRAFT đã rời trạng thái CREATED; không thể hủy an toàn.',1;
            FETCH NEXT FROM c INTO @Hu,@Life;
        END;
        CLOSE c; DEALLOCATE c;
        UPDATE MES.FVN_HandlingUnitOperation
           SET OperationStatus='CANCELLED',CancelledBy=@ActorCode,CancelledAtUtc=SYSUTCDATETIME(),CancelReason=@CancelReason
        WHERE OperationId=@OperationId AND OperationStatus='DRAFT';
        IF @@ROWCOUNT<>1 THROW 60044,N'Chứng từ đã thay đổi đồng thời; không thể hủy.',1;
        COMMIT;
        SELECT OperationId,OperationStatus,CancelledBy,CancelledAtUtc,CancelReason
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','c')>=0 CLOSE c;
        IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* A posted component receipt is the stock-entry boundary for a component tem HU. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle
ON MES.FVN_ComponentReceiptLine
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId
        JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=i.ComponentLotId
        WHERE i.InventoryTransactionId IS NOT NULL
          AND (d.InventoryTransactionId IS NULL OR d.InventoryTransactionId<>i.InventoryTransactionId)
          AND i.ReceivedQty<cl.IssuedQty-cl.ReceivedQty
    )
        THROW 60051,N'Giai đoạn 1 chưa cho phép nhận một phần tem linh kiện trên cùng QR; không ghi nhận số lượng lẻ cho đến khi luồng receipt-split phát hành HU/QR riêng được triển khai.',1;
    DECLARE @Line bigint,@Hu bigint,@Life varchar(24),@Key nvarchar(180),@Actor nvarchar(128);
    DECLARE r CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ComponentReceiptLineId,h.HandlingUnitId,N''MES-RECEIPT''
        FROM inserted i
        JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId
        JOIN MES.FVN_HandlingUnit h ON h.QrPayload=i.QrPayload AND h.SiteCode=i.SiteCode
        WHERE i.InventoryTransactionId IS NOT NULL
          AND (d.InventoryTransactionId IS NULL OR d.InventoryTransactionId<>i.InventoryTransactionId);
    OPEN r;
    FETCH NEXT FROM r INTO @Line,@Hu,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        IF @Life IS NULL
        BEGIN
            SET @Key=N''M300-CR-''+CONVERT(nvarchar(20),@Line)+N''-BASE'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''AWAITING_RECEIPT'',''HU_CREATED'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_RECEIPT'',@Line;
            SET @Life=''AWAITING_RECEIPT'';
        END
        IF @Life=''LEGACY_UNCLASSIFIED''
        BEGIN
            SET @Key=N''M300-CR-''+CONVERT(nvarchar(20),@Line)+N''-CLASSIFY'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_RECEIPT'',@Line;
        END
        ELSE IF @Life IN(''AWAITING_RECEIPT'',''CREATED'',''IN_STOCK'')
        BEGIN
            SET @Key=N''M300-CR-''+CONVERT(nvarchar(20),@Line)+N''-POSTED'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RECEIVED_INTO_STOCK'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_RECEIPT'',@Line;
        END
        ELSE IF @Life NOT IN(''LEGACY_UNCLASSIFIED'')
            THROW 60050,N''Không thể nhập thêm vào HU đã RESERVED/CONSUMED/SHIPPED/VOID/RETIRED/HOLD.'',1;
        FETCH NEXT FROM r INTO @Line,@Hu,@Actor;
    END;
    CLOSE r; DEALLOCATE r;
END;');
GO

/* Full-HU issue/consumption is enforced after the stock procedure writes its ledger event.
   A trigger failure rolls back the enclosing inventory transaction, so partial use must SPLIT first. */
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle
ON MES.FVN_HandlingUnitMaterialEvent
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT SUM(e.Quantity) FROM MES.FVN_HandlingUnitMaterialEvent e
                WHERE e.HandlingUnitId=i.HandlingUnitId AND e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP''))<>c.PackedQty
    )
        THROW 60060,N''Giai đoạn 1: phải tách HU trước; chỉ được xuất toàn bộ số lượng còn lại của HU sang WIP.'',1;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType=''NG_RETURN''
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT ISNULL(SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>0
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
    )
        THROW 60064,N''Giai đoạn 1: NG return phải trả toàn bộ HU đang ở WIP; nếu trả một phần phải tách HU trước.'',1;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
        WHERE i.EventType=''CONSUME_FROM_WIP''
        GROUP BY i.HandlingUnitId,c.PackedQty
        HAVING (SELECT ISNULL(SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'') THEN e.Quantity ELSE -e.Quantity END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>0
            OR (SELECT ISNULL(SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END),0)
                FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<>c.PackedQty
    )
        THROW 60061,N''Giai đoạn 1: phải tách HU trước; chỉ được tiêu hao toàn bộ số lượng WIP còn lại của HU.'',1;

    DECLARE @Hu bigint,@Event bigint,@Type varchar(24),@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.HandlingUnitId,i.HandlingUnitMaterialEventId,i.EventType,i.ActorCode
        FROM inserted i WHERE i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''CONSUME_FROM_WIP'',''NG_RETURN'');
    OPEN c;
    FETCH NEXT FROM c INTO @Hu,@Event,@Type,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        IF @Type IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
        BEGIN
            IF @Life=''IN_STOCK''
            BEGIN
                SET @Key=N''M300-ISSUE-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''RESERVED'',''RESERVED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-ISSUE-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''RESERVED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''RESERVED''
                THROW 60062,N''Chỉ HU IN_STOCK hoặc RESERVED mới được xuất vào WIP.'',1;
        END
        ELSE IF @Type=''NG_RETURN''
        BEGIN
            IF @Life=''RESERVED''
            BEGIN
                SET @Key=N''M300-NG-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''HOLD'',''HOLD'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-NG-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''HOLD'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''HOLD''
                THROW 60066,N''HU phải RESERVED trước khi chuyển trả NG vào HOLD.'',1;
        END
        ELSE
        BEGIN
            IF @Life=''RESERVED''
            BEGIN
                SET @Key=N''M300-CONSUME-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''CONSUMED'',''ISSUED_TO_PRODUCTION'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-CONSUME-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''CONSUMED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event;
            END
            ELSE IF ISNULL(@Life,'''')<>''CONSUMED''
                THROW 60063,N''HU phải RESERVED trước khi tiêu hao; cần phân loại WIP lịch sử trước.'',1;
        END;
        FETCH NEXT FROM c INTO @Hu,@Event,@Type,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* Delivery allocation is the authoritative shipment boundary; lifecycle and physical status stay in one transaction. */
IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle
ON MES.FVN_DeliveryAllocation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Scan bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT s.DeliveryScanId,s.HandlingUnitId,N''MES-DELIVERY''
        FROM inserted i
        JOIN deleted d ON d.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        WHERE i.AllocationStatus=''POSTED'' AND ISNULL(d.AllocationStatus,'''')<>''POSTED''
          AND s.HandlingUnitId IS NOT NULL;
    OPEN c;
    FETCH NEXT FROM c INTO @Scan,@Hu,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        SET @Key=N''M300-SHIP-''+CONVERT(nvarchar(20),@Scan)+N''-''+CONVERT(nvarchar(20),@Hu);
        IF @Life IN(''IN_STOCK'',''RESERVED'')
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''SHIPPED'',''SHIPPED'',@Key,@Actor,
                NULL,NULL,N''DELIVERY_SCAN'',@Scan;
        ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''SHIPPED'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''DELIVERY_SCAN'',@Scan;
        ELSE IF ISNULL(@Life,'''')<>''SHIPPED''
            THROW 60070,N''Chỉ HU IN_STOCK/RESERVED mới được xuất hàng; HU chưa phân loại phải được đối soát.'',1;
        FETCH NEXT FROM c INTO @Scan,@Hu,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* Extend objective legacy evidence with posted component receipts and HU WIP attribution. */
ALTER VIEW MES.vw_FVN_HandlingUnitLegacyEvidence
AS
WITH cq AS
(
    SELECT HandlingUnitId,SUM(PackedQty) AS ContentQty
    FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId
),
cr AS
(
    SELECT SiteCode,QrPayload,SUM(ReceivedQty) AS ReceiptQty
    FROM MES.FVN_ComponentReceiptLine
    WHERE InventoryTransactionId IS NOT NULL
    GROUP BY SiteCode,QrPayload
),
we AS
(
    SELECT HandlingUnitId,
           SUM(CASE WHEN EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN Quantity ELSE 0 END) AS WipIssuedQty,
           SUM(CASE WHEN EventType='CONSUME_FROM_WIP' THEN Quantity ELSE 0 END) AS WipConsumedQty,
           SUM(CASE WHEN EventType='NG_RETURN' THEN Quantity ELSE 0 END) AS WipReturnedQty
    FROM MES.FVN_HandlingUnitMaterialEvent
    GROUP BY HandlingUnitId
),
fg AS
(
    SELECT ct.HandlingUnitId,ct.CartonId,v.PackageStatus,d.Status AS DistributionStatus,
           ISNULL((SELECT SUM(r.Qty) FROM MES.FVN_ProductionOutputReceipt r
                   WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='POSTED'),0) AS PostedQty,
           (SELECT COUNT(*) FROM MES.FVN_ProductionOutputReceipt r
            WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='PENDING') AS PendingCount
    FROM MES.FVN_ProductionOutputCarton ct
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
),
x AS
(
    SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
           ISNULL(cq.ContentQty,0) AS ContentQty,cr.ReceiptQty,
           ISNULL(we.WipIssuedQty,0) AS WipIssuedQty,ISNULL(we.WipConsumedQty,0) AS WipConsumedQty,ISNULL(we.WipReturnedQty,0) AS WipReturnedQty,
           CASE
             WHEN h.HandlingUnitStatus='VOID' THEN 'VOID'
             WHEN h.HandlingUnitStatus='SHIPPED' THEN 'SHIPPED'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND ISNULL(we.WipIssuedQty,0)=0 THEN 'IN_STOCK'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipReturnedQty=ISNULL(cq.ContentQty,0) THEN 'HOLD'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipConsumedQty=ISNULL(cq.ContentQty,0) THEN 'CONSUMED'
             WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND we.WipIssuedQty=ISNULL(cq.ContentQty,0)
                  AND we.WipConsumedQty<we.WipIssuedQty THEN 'RESERVED'
             WHEN fg.CartonId IS NOT NULL
                  AND fg.PostedQty>=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0
                  AND h.HandlingUnitStatus='SEALED' THEN 'IN_STOCK'
             WHEN fg.CartonId IS NOT NULL AND fg.PostedQty=0 AND fg.PendingCount=0
                  AND fg.PackageStatus<>'CANCELLED' AND fg.DistributionStatus='RECORDED'
                  AND h.HandlingUnitStatus='SEALED' THEN 'AWAITING_RECEIPT'
             ELSE NULL
           END AS SuggestedState,
           CASE WHEN h.HandlingUnitStatus IN('VOID','SHIPPED') THEN 'HU_STATUS'
                WHEN cr.ReceiptQty=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0 THEN 'COMPONENT_RECEIPT_AND_WIP_LEDGER'
                WHEN fg.CartonId IS NOT NULL THEN 'FG_RECEIPT_LEDGER' ELSE 'NONE' END AS EvidenceSource
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitLifecycle lc
      ON lc.HandlingUnitId=h.HandlingUnitId AND lc.LifecycleState='LEGACY_UNCLASSIFIED'
    LEFT JOIN cq ON cq.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN cr ON cr.SiteCode=h.SiteCode AND cr.QrPayload=h.QrPayload
    LEFT JOIN we ON we.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN fg ON fg.HandlingUnitId=h.HandlingUnitId
)
SELECT HandlingUnitId,SiteCode,ContainerCode,QrPayload,HandlingUnitStatus,ContentQty,
       SuggestedState,EvidenceSource,
       CASE WHEN SuggestedState IS NULL THEN 'NEEDS_REVIEW' ELSE 'CERTAIN' END AS Confidence
FROM x;
GO

/* A posted FG receipt activates the same HU QR; partial carton receipt must be split to a new HU first. */
IF OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle
ON MES.FVN_ProductionOutputReceipt
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND ISNULL(d.ReceiptStatus,'''')<>''POSTED'' AND i.Qty<>c.PackedQty
    )
        THROW 60055,N''Giai đoạn 1: phải tách carton thành HU/QR riêng trước khi nhập một phần số lượng.'',1;
    DECLARE @Receipt bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ReceiptId,ct.HandlingUnitId,
               COALESCE(NULLIF(i.PostedBy,N''''),NULLIF(i.CreatedBy,N''''),N''MES-FG-RECEIPT'')
        FROM inserted i
        JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND (ISNULL(d.ReceiptStatus,'''')<>''POSTED'' OR d.InventoryTransactionId IS NULL);
    OPEN c;
    FETCH NEXT FROM c INTO @Receipt,@Hu,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        IF @Life IS NULL
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-BASE'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''AWAITING_RECEIPT'',''HU_CREATED'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
            SET @Life=''AWAITING_RECEIPT'';
        END
        IF @Life=''LEGACY_UNCLASSIFIED''
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-CLASSIFY'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
        END
        ELSE IF @Life IN(''AWAITING_RECEIPT'',''CREATED'',''IN_STOCK'')
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-POSTED'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RECEIVED_INTO_STOCK'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt;
        END
        ELSE IF ISNULL(@Life,'''')<>''LEGACY_UNCLASSIFIED''
            THROW 60056,N''Không thể nhập FG vào HU đã RESERVED/CONSUMED/SHIPPED/VOID/RETIRED/HOLD.'',1;
        FETCH NEXT FROM c INTO @Receipt,@Hu,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* NG return moves the same HU into HOLD; RELEASE restores the same HU/QR, other dispositions retire it as VOID. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle
ON MES.FVN_ComponentNgReturnLine
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Line bigint,@Hu bigint,@Disposition varchar(16),@Actor nvarchar(128),@Life varchar(24),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.NgReturnLineId,i.HandlingUnitId,i.Disposition,
               COALESCE(NULLIF(i.DispositionBy,N''''),N''MES-NG-DISPOSITION'')
        FROM inserted i
        JOIN deleted d ON d.NgReturnLineId=i.NgReturnLineId
        WHERE i.Disposition IS NOT NULL AND ISNULL(d.Disposition,'''')<>i.Disposition;
    OPEN c;
    FETCH NEXT FROM c INTO @Line,@Hu,@Disposition,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Life=NULL;
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@Hu;
        SET @Key=N''M300-NG-DISP-''+CONVERT(nvarchar(20),@Line)+N''-''+@Disposition;
        IF @Disposition=''RELEASE'' AND @Life=''HOLD''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RELEASED_FROM_HOLD'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line;
        ELSE IF @Disposition IN(''SCRAP'',''RETURN_SUPPLIER'') AND @Life=''HOLD''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''VOID'',''VOIDED'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line;
        ELSE IF ISNULL(@Life,'''') NOT IN(''IN_STOCK'',''VOID'')
            THROW 60065,N''HU NG phải ở HOLD trước khi xử lý disposition; cần đối soát lifecycle.'',1;
        FETCH NEXT FROM c INTO @Line,@Hu,@Disposition,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

/* NG_RETURN is a separate WIP reversal, not production consumption. Keep it visible in the HU balance. */
ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
       c.PartNo,c.MaterialLotId,ml.LotNo AS LotNo,c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)
                       -ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
            THEN x.OpeningWipQty+x.IssuedToWipQty-x.ConsumedQty-x.NgReturnedQty ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
            THEN c.PackedQty-x.OpeningWipQty-x.IssuedToWipQty ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
           THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'SPLIT_IN_USE' ELSE 'SPLIT_PART_WIP' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0 THEN 'PART_AVAILABLE'
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN 'NG_RETURNED'
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
           THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'WIP_IN_USE' ELSE 'WIP_AVAILABLE' END
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'CONSUMED'
         ELSE 'NOT_ISSUED' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
    SELECT SUM(CASE WHEN e.EventType='OPENING_WIP' THEN e.Quantity ELSE 0 END) AS OpeningWipQty,
           SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE') THEN e.Quantity ELSE 0 END) AS IssuedToWipQty,
           SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) AS ConsumedQty,
           SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) AS NgReturnedQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId=h.HandlingUnitId
) x;
GO

/* Common reconciliation: component and FG cartons are both grouped by canonical Site+Part+MaterialLot. */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation
AS
WITH hu AS
(
    SELECT h.SiteCode,c.PartNo,c.MaterialLotId,
           COUNT(DISTINCT CASE WHEN l.LifecycleState IN('IN_STOCK','RESERVED','HOLD') THEN h.HandlingUnitId END) AS ActiveHandlingUnitCount,
           SUM(CASE WHEN l.LifecycleState IN('IN_STOCK','RESERVED','HOLD')
                    THEN c.PackedQty ELSE CONVERT(decimal(19,6),0) END) AS HandlingUnitQty,
           SUM(CASE WHEN ISNULL(l.LifecycleState,'LEGACY_UNCLASSIFIED')='LEGACY_UNCLASSIFIED'
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS UnclassifiedHandlingUnitCount
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
    GROUP BY h.SiteCode,c.PartNo,c.MaterialLotId
),
inv AS
(
    SELECT SiteCode,PartNo,MaterialLotId,
           SUM(OnHandQty) AS CanonicalOnHandQty,
           SUM(ReservedQty) AS CanonicalReservedQty,
           SUM(OnHandQty-ReservedQty) AS CanonicalAvailableQty
    FROM MES.FVN_InventoryBalance
    GROUP BY SiteCode,PartNo,MaterialLotId
)
SELECT COALESCE(h.SiteCode,i.SiteCode) AS SiteCode,
       COALESCE(h.PartNo,i.PartNo) AS PartNo,
       COALESCE(h.MaterialLotId,i.MaterialLotId) AS MaterialLotId,
       ISNULL(h.ActiveHandlingUnitCount,0) AS ActiveHandlingUnitCount,
       CONVERT(decimal(19,6),ISNULL(h.HandlingUnitQty,0)) AS HandlingUnitQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalOnHandQty,0)) AS CanonicalOnHandQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalReservedQty,0)) AS CanonicalReservedQty,
       CONVERT(decimal(19,6),ISNULL(i.CanonicalAvailableQty,0)) AS CanonicalAvailableQty,
       CONVERT(decimal(19,6),ISNULL(h.HandlingUnitQty,0)-ISNULL(i.CanonicalOnHandQty,0)) AS VarianceQty,
       ISNULL(h.UnclassifiedHandlingUnitCount,0) AS UnclassifiedHandlingUnitCount
FROM hu h
FULL OUTER JOIN inv i ON i.SiteCode=h.SiteCode AND i.PartNo=h.PartNo AND i.MaterialLotId=h.MaterialLotId;
GO

IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitPhase1Readiness AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitPhase1Readiness
AS
SELECT c.PhaseStatus,c.CutoverAtUtc,c.CutoverBy,c.Notes,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnit h
        WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId)) AS MissingLifecycleCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED') AS UnclassifiedHuCount,
       (SELECT COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) q) AS MultiLotHuGroups,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT') AS DraftOperationCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED') AS PendingLabelPrintCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN') AS LegacySplitMergeOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN') AS LegacyComponentCombineOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN') AS LegacyFgCombineOpenCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLot WHERE ReceivedQty>0 AND ReceivedQty<IssuedQty)
        + (SELECT COUNT_BIG(*) FROM (SELECT ComponentLotId FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1) q) AS PartialComponentLotReceiptCount
FROM MES.FVN_HandlingUnitPhase1Control c WHERE c.ControlId=1;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate
    @ActorCode nvarchar(128),@Notes nvarchar(400)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @ActorCode IS NULL THROW 60080,N'ActorCode là bắt buộc để kích hoạt cutover.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WITH(UPDLOCK,HOLDLOCK)
                  WHERE ControlId=1 AND PhaseStatus='ACTIVE')
        BEGIN
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h
                  WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId))
            THROW 60081,N'Còn HU chưa có lifecycle row.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
            THROW 60082,N'Còn HU LEGACY_UNCLASSIFIED; phải đối soát và phân loại trước cutover.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
            THROW 60083,N'Còn HU nhiều LOT; Phase 1 yêu cầu một LOT trên mỗi HU.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT')
            THROW 60084,N'Còn chứng từ HU DRAFT chưa POST/CANCEL.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED')
            THROW 60085,N'Còn yêu cầu in tem chưa hoàn tất.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN')
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN')
           OR EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE Status='OPEN')
            THROW 60086,N'Còn chứng từ tách/gộp kiểu cũ đang OPEN.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h
                  JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                  WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
                    AND h.HandlingUnitStatus='SEALED')
            THROW 60087,N'Còn HU terminal/HOLD nhưng physical status vẫn SEALED.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE ReceivedQty>0 AND ReceivedQty<IssuedQty)
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1)
            THROW 60088,N'Còn tem linh kiện nhận nhiều đợt/nhận một phần chưa được tách thành HU/QR riêng; phải đối soát trước cutover.',1;
        EXEC MES.usp_FVN_HandlingUnit_SetLegacyTransformMode @Mode='BLOCK',@ActorCode=@ActorCode;
        UPDATE MES.FVN_HandlingUnitPhase1Control
           SET PhaseStatus='ACTIVE',CutoverAtUtc=SYSUTCDATETIME(),CutoverBy=@ActorCode,
               Notes=@Notes,UpdatedAtUtc=SYSUTCDATETIME()
        WHERE ControlId=1 AND PhaseStatus='PREPARING';
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NULL
 THROW 60090,N'Thiếu đối tượng sau khi cài migration 300.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('300',N'Phase 1 HU APIs, single-lot safety, lifecycle integrations, reconciliation and cutover gate');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO
