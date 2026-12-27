/*
 Migration 300: Phase 1 operational closure for Handling Units.
 - Preserve one PartNo + one MaterialLot per HU until every legacy reader is upgraded.
 - Add idempotent SPLIT/MERGE draft, line, output-HU issuance and cancel APIs.
 - Keep generated HU QR immutable; cancelled draft outputs become VOID and QR is never reused.
 - Bind posted component receipt / issue / consumption / delivery events to HU lifecycle.
 - Split partial component receipts into a pending supplier-QR source HU and a newly labelled FVN-HU output; persist receipt-line mapping and append-only allocation audit.
 - Print the new HU label immediately and keep a persistent QR-based reprint workflow.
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
  OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') IS NULL
  OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentNgReturnLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NULL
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
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy') IS NULL
        ALTER TABLE MES.FVN_HandlingUnitOperationLine ADD AddedBy nvarchar(128) NULL;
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
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptLine_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptLine_ReceivedLabelPrint')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedLabelPrint
            FOREIGN KEY(ReceivedLabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptHUAllocation_Line')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Line
            FOREIGN KEY(ComponentReceiptLineId) REFERENCES MES.FVN_ComponentReceiptLine(ComponentReceiptLineId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptHUAllocation_SourceHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_SourceHU
            FOREIGN KEY(SourceHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptHUAllocation_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptHUAllocation_Print')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Print
            FOREIGN KEY(LabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);
    IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'UX_FVN_ComponentReceiptLine_ReceivedHU')
        CREATE UNIQUE INDEX UX_FVN_ComponentReceiptLine_ReceivedHU ON MES.FVN_ComponentReceiptLine(ReceivedHandlingUnitId) WHERE ReceivedHandlingUnitId IS NOT NULL;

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

    /* Backfill any HU created between 297 and 300; never leave a HU without lifecycle history. */
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                  WHERE FromState='NONE' AND ToState='LEGACY_UNCLASSIFIED' AND EventType='STATUS_CORRECTED')
        INSERT MES.FVN_HandlingUnitLifecycleTransition(FromState,ToState,EventType)
        VALUES('NONE','LEGACY_UNCLASSIFIED','STATUS_CORRECTED');

    DECLARE @BackfillHu bigint,@BackfillKey nvarchar(180);
    DECLARE b CURSOR LOCAL FAST_FORWARD FOR
        SELECT h.HandlingUnitId
        FROM MES.FVN_HandlingUnit h
        WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId)
        ORDER BY h.HandlingUnitId;
    OPEN b;
    FETCH NEXT FROM b INTO @BackfillHu;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @BackfillKey=N'M300-BACKFILL-'+CONVERT(nvarchar(20),@BackfillHu);
        EXEC MES.usp_FVN_HandlingUnit_Transition
            @HandlingUnitId=@BackfillHu,@ToState='LEGACY_UNCLASSIFIED',@EventType='STATUS_CORRECTED',
            @IdempotencyKey=@BackfillKey,@ActorCode=N'M300-BACKFILL',
            @SourceDocumentType=N'M300_BACKFILL',@SourceDocumentId=@BackfillHu;
        FETCH NEXT FROM b INTO @BackfillHu;
    END;
    CLOSE b; DEALLOCATE b;

    /* Safe legacy mapping: only one fully received receipt line with an exact one-HU quantity match. */
    ;WITH FullReceipt AS
    (
        SELECT r.ComponentReceiptLineId,r.ComponentLotId,r.ReceivedQty,h.HandlingUnitId,
               COUNT_BIG(*) OVER(PARTITION BY r.ComponentLotId) AS ReceiptLineCount
        FROM MES.FVN_ComponentReceiptLine r
        JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=r.ComponentLotId
        JOIN MES.FVN_HandlingUnit h ON h.SiteCode=r.SiteCode AND h.QrPayload=r.QrPayload
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
             AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo
        WHERE r.InventoryTransactionId IS NOT NULL AND r.ReceivedHandlingUnitId IS NULL
          AND cl.ReceivedQty>=cl.IssuedQty AND r.ReceivedQty=cl.IssuedQty AND c.PackedQty=cl.IssuedQty
    )
    UPDATE r SET ReceivedHandlingUnitId=f.HandlingUnitId
    FROM MES.FVN_ComponentReceiptLine r
    JOIN FullReceipt f ON f.ComponentReceiptLineId=r.ComponentReceiptLineId
    WHERE f.ReceiptLineCount=1;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,
         ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy)
    SELECT r.ComponentReceiptLineId,r.ComponentLotId,r.ReceivedHandlingUnitId,r.ReceivedHandlingUnitId,
           r.ReceivedQty,r.ReceivedQty,0,'FULL',N'M300-LEGACY-MAP'
    FROM MES.FVN_ComponentReceiptLine r
    WHERE r.ReceivedHandlingUnitId IS NOT NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                     WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId);

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Suppress nested resultsets when lifecycle transitions are invoked by triggers and receipt helpers. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Transition
    @HandlingUnitId bigint,@ToState varchar(24),@EventType varchar(32),@IdempotencyKey nvarchar(180),@ActorCode nvarchar(128),
    @OperationId bigint=NULL,@OperationLineId bigint=NULL,@SourceDocumentType nvarchar(60)=NULL,
    @SourceDocumentId bigint=NULL,@ReturnResult bit=1
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 59740,N'IdempotencyKey và ActorCode là bắt buộc.',1;
    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    IF @own=1 BEGIN TRAN;
    BEGIN TRY
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HandlingUnitId)
            THROW 59741,N'Không tìm thấy HU.',1;
        DECLARE @ev bigint,@evHu bigint,@evTo varchar(24),@evType varchar(32);
        SELECT @ev=LifecycleEventId,@evHu=HandlingUnitId,@evTo=ToState,@evType=EventType
        FROM MES.FVN_HandlingUnitLifecycleEvent WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;
        IF @ev IS NOT NULL
        BEGIN
            IF @evHu<>@HandlingUnitId OR @evTo<>@ToState OR @evType<>@EventType
                THROW 59742,N'IdempotencyKey đã dùng cho thao tác khác.',1;
        END
        ELSE
        BEGIN
            DECLARE @from varchar(24)=(SELECT LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
                                       WHERE HandlingUnitId=@HandlingUnitId);
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                          WHERE FromState=ISNULL(@from,'NONE') AND ToState=@ToState AND EventType=@EventType)
                THROW 59743,N'Chuyển trạng thái HU không hợp lệ theo ma trận vòng đời.',1;
            DECLARE @before decimal(19,6)=(SELECT SUM(PackedQty) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId);
            DECLARE @after decimal(19,6)=CASE WHEN @ToState IN('RETIRED','CONSUMED','SHIPPED','VOID') THEN 0 ELSE @before END;
            EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=1;
            IF @from IS NULL
                INSERT MES.FVN_HandlingUnitLifecycle(HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
                VALUES(@HandlingUnitId,@ToState,SYSUTCDATETIME(),@ActorCode);
            ELSE
                UPDATE MES.FVN_HandlingUnitLifecycle
                   SET LifecycleState=@ToState,StateChangedAtUtc=SYSUTCDATETIME(),StateChangedBy=@ActorCode
                WHERE HandlingUnitId=@HandlingUnitId;
            EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=0;
            INSERT MES.FVN_HandlingUnitLifecycleEvent
                (HandlingUnitId,EventType,FromState,ToState,QuantityBefore,QuantityAfter,
                 OperationId,OperationLineId,SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
            VALUES(@HandlingUnitId,@EventType,@from,@ToState,@before,@after,
                   @OperationId,@OperationLineId,@SourceDocumentType,@SourceDocumentId,@IdempotencyKey,@ActorCode);
        END;
        IF @own=1 COMMIT;
        IF @ReturnResult=1
            SELECT HandlingUnitId,LifecycleState,StateChangedAtUtc
            FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=0;
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* Every HU created after 293 receives a lifecycle row immediately; no post-cutover HU is untracked; no post-cutover HU is untracked. */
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
            @PrintKey nvarchar(180),@PrintId bigint,@SplitMode varchar(12),@Lock int;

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

    DECLARE @Resource nvarchar(255)=N'FVN_TemHandlingUnit:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60060,N'Không khóa được component tem.',1;

    SELECT @SourceHuId=HandlingUnitId,@SourceSite=SiteCode,@SourceStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;

    IF @SourceHuId IS NULL
    BEGIN
        SET @NewCode=LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80);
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

        DECLARE @CrSourceKey nvarchar(200);
        SET @CrSourceKey=CASE WHEN @RemainingAfter>0 THEN N'M300-CR-SOURCE-' ELSE N'M300-CR-FULL-' END+CONVERT(nvarchar(20),@ReceiptLineId);
        IF @RemainingAfter>0
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'AWAITING_RECEIPT','PRODUCTION_RELEASED',
                @CrSourceKey,@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
        ELSE
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
                @CrSourceKey,@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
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
        DECLARE @CrFinalKey nvarchar(200);
        SET @CrFinalKey=N'M300-CR-FINAL-'+CONVERT(nvarchar(20),@ReceiptLineId);
        IF @RemainingAfter=0
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
                @CrFinalKey,@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
    END;

    IF @RemainingAfter>0
    BEGIN
        IF NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'') IS NULL
           OR NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'') IS NULL
            THROW 60065,N'Nhận một phần cần LabelTemplateCode/Version để phát hành và in QR HU riêng.',1;

        SET @NewUid=NEWID();
        SET @ReceivedQr=N'FVN-HU:'+CONVERT(nvarchar(36),@NewUid);
        SET @NewCode=N'HU-'+REPLACE(CONVERT(nvarchar(36),@NewUid),N'-',N'');
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@NewUid,@Site,@NewCode,@ReceivedQr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
        SET @ReceivedHuId=CONVERT(bigint,SCOPE_IDENTITY());

        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@ReceivedHuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
        DECLARE @CrOutputKey nvarchar(200);
        SET @CrOutputKey=N'M300-CR-OUTPUT-'+CONVERT(nvarchar(20),@ReceiptLineId);
        EXEC MES.usp_FVN_HandlingUnit_Transition @ReceivedHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
            @CrOutputKey,@Actor,
            NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;

        SET @PrintKey=N'M300-CR-PRINT-'+CONVERT(nvarchar(20),@ReceiptLineId);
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

/* Extend the component receipt API with label template metadata for partial-receipt HU output. */
ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post
    @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(500),
    @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
    @IdempotencyKey nvarchar(180),@ReceivedAtUtc datetime2(3)=NULL,
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL THROW 53220,'SiteCode is required.',1;
    IF NULLIF(LTRIM(RTRIM(@ReceiptNo)),N'') IS NULL THROW 53221,'ReceiptNo is required.',1;
    IF NULLIF(LTRIM(RTRIM(@QrPayload)),N'') IS NULL THROW 53222,'QR payload is required.',1;
    IF @Quantity<=0 THROW 53223,'Receive quantity must be positive.',1;
    IF @Quantity<>CONVERT(decimal(18,3),@Quantity) THROW 53234,'Receive quantity supports at most three decimal places.',1;
    IF @TargetSlotId IS NULL OR @TargetSlotId<=0 THROW 53224,'Target Slot is required.',1;
    IF NULLIF(LTRIM(RTRIM(@ReceivedBy)),N'') IS NULL THROW 53225,'ReceivedBy is required.',1;
    IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL THROW 53226,'IdempotencyKey is required.',1;
    SET @ReceivedAtUtc=ISNULL(@ReceivedAtUtc,SYSUTCDATETIME());

    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine
                  WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode
                    AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
        BEGIN
            SELECT TOP(1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,
                   ComponentLotId,MaterialLotId,ReceivedQty
            FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
            RETURN;
        END;
        THROW 53233,'This IdempotencyKey was already used by a different receiving request.',1;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=1;

        DECLARE @ComponentLotId bigint,@MaterialLotId bigint,@PartNo nvarchar(100),
            @LotSite nvarchar(30),@IssuedQty decimal(18,3),@ReceivedQty decimal(18,3),
            @ReceiptId bigint,@ReceiptLineId bigint,@TxnId bigint,@SlotId int,@POId bigint;

        SELECT @ComponentLotId=ComponentLotId,@MaterialLotId=MaterialLotId,
               @PartNo=PartNo,@LotSite=SiteCode,@IssuedQty=IssuedQty,@ReceivedQty=ReceivedQty
        FROM MES.FVN_ComponentLot WITH(UPDLOCK,HOLDLOCK)
        WHERE QrPayload=@QrPayload AND Status IN('ISSUED','PARTIALLY_RECEIVED');
        IF @ComponentLotId IS NULL
        BEGIN
            IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine
                      WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode
                        AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
            BEGIN
                COMMIT TRANSACTION;
                EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
                SELECT TOP(1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,
                       ComponentLotId,MaterialLotId,ReceivedQty
                FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
                RETURN;
            END;
            THROW 53227,'QR is not a valid active MES component LOT label.',1;
        END;
        IF @LotSite<>@SiteCode THROW 53228,'QR SiteCode does not match receiving site.',1;
        IF @MaterialLotId IS NULL THROW 53229,'Component LOT is not linked to canonical MES MaterialLot.',1;
        IF @ReceivedQty+@Quantity>@IssuedQty
            THROW 53230,'Receive quantity exceeds the remaining issued quantity.',1;

        SELECT @POId=h.PurchaseOrderId
        FROM MES.FVN_ComponentPurchaseOrder h
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=h.PurchaseOrderId
        WHERE l.PurchaseOrderLineId=(SELECT PurchaseOrderLineId FROM MES.FVN_ComponentLot WHERE ComponentLotId=@ComponentLotId);

        IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation
                      WHERE SiteCode=@SiteCode AND SlotId=@TargetSlotId AND IsPrimary=1 AND IsActive=1)
            THROW 53232,'Target Slot has no active primary MES location mapping for this Site.',1;

        SELECT @ReceiptId=ComponentReceiptId
        FROM MES.FVN_ComponentReceipt WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND ReceiptNo=@ReceiptNo;
        IF @ReceiptId IS NULL
        BEGIN
            INSERT MES.FVN_ComponentReceipt(SiteCode,ReceiptNo,ReceivedAtUtc,ReceivedBy,Status)
            VALUES(@SiteCode,@ReceiptNo,@ReceivedAtUtc,@ReceivedBy,'POSTED');
            SET @ReceiptId=SCOPE_IDENTITY();
        END;

        INSERT MES.FVN_ComponentReceiptLine
            (ComponentReceiptId,ComponentLotId,MaterialLotId,SiteCode,PartNo,ReceivedQty,
             TargetSlotId,IdempotencyKey,QrPayload,ReceivedAtUtc)
        VALUES(@ReceiptId,@ComponentLotId,@MaterialLotId,@SiteCode,@PartNo,@Quantity,
               @TargetSlotId,@IdempotencyKey,@QrPayload,@ReceivedAtUtc);
        SET @ReceiptLineId=SCOPE_IDENTITY();

        EXEC dbo.usp_FVN_PCTP_PostStockMovement
            @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@MaterialLotId,
            @MovementType='RECEIPT',@Quantity=@Quantity,@ReferenceType='COMPONENT_PO_RECEIPT',
            @IdempotencyKey=@IdempotencyKey,@ActorCode=@ReceivedBy,
            @InventoryTransactionId=@TxnId OUTPUT,@ToSlotId=@TargetSlotId,
            @ToStockState='AVAILABLE',@ReferenceNo=@ReceiptNo,
            @ReferenceLineNo=@ReceiptLineId,@TransactionAtUtc=@ReceivedAtUtc;

        UPDATE MES.FVN_ComponentReceiptLine
           SET InventoryTransactionId=@TxnId
        WHERE ComponentReceiptLineId=@ReceiptLineId;

        UPDATE MES.FVN_ComponentLot
           SET ReceivedQty=ReceivedQty+@Quantity,
               Status=CASE WHEN ReceivedQty+@Quantity>=IssuedQty THEN 'RECEIVED' ELSE 'PARTIALLY_RECEIVED' END
        WHERE ComponentLotId=@ComponentLotId;

        UPDATE MES.FVN_MaterialLot SET LotStatus='AVAILABLE'
        WHERE MaterialLotId=@MaterialLotId AND LotStatus IN('BLOCKED','RECEIVED');

        UPDATE l SET ReceivedQty=l.ReceivedQty+@Quantity
        FROM MES.FVN_ComponentPurchaseOrderLine l
        JOIN MES.FVN_ComponentLot c ON c.PurchaseOrderLineId=l.PurchaseOrderLineId
        WHERE c.ComponentLotId=@ComponentLotId;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId=@POId,@ActorCode=@ReceivedBy;
        EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
            @ComponentLotId=@ComponentLotId,@Quantity=@Quantity,@Actor=@ReceivedBy,
            @ReceiptLineId=@ReceiptLineId,@LabelTemplateCode=@LabelTemplateCode,
            @LabelTemplateVersion=@LabelTemplateVersion;

        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
        COMMIT TRANSACTION;

        SELECT @ReceiptId AS ComponentReceiptId,@ReceiptLineId AS ComponentReceiptLineId,
               @TxnId AS InventoryTransactionId,@ComponentLotId AS ComponentLotId,
               @MaterialLotId AS MaterialLotId,@Quantity AS ReceivedQty;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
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
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0
       OR @LineRole IS NULL OR @LineRole NOT IN('SOURCE','OUTPUT')
       OR @HandlingUnitId IS NULL OR @HandlingUnitId<=0 OR @MaterialLotId IS NULL OR @MaterialLotId<=0
       OR @PartNo IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ActorCode IS NULL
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
                  WHERE OperationId=@OperationId AND [LineNo]=@LineNo)
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                          WHERE OperationId=@OperationId AND [LineNo]=@LineNo AND LineRole=@LineRole
                            AND HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId
                            AND PartNo=@PartNo AND Quantity=@Quantity)
                THROW 60023,N'LineNo đã được dùng cho dữ liệu khác.',1;
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
            RETURN;
        END;
        SELECT @HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus,@HuPart=c.PartNo,
               @HuLot=c.MaterialLotId,@HuQty=c.PackedQty,@Life=l.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=h.HandlingUnitId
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
            (OperationId,[LineNo],LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity,AddedBy)
        VALUES(@OperationId,@LineNo,@LineRole,@HandlingUnitId,@MaterialLotId,@PartNo,@Quantity,@ActorCode);
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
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
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0
       OR @MaterialLotId IS NULL OR @MaterialLotId<=0 OR @Quantity IS NULL OR @Quantity<=0
       OR @ActorCode IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
        THROW 60030,N'Thông tin tạo HU đầu ra không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@OpStatus varchar(12),@Part nvarchar(100),@LotSite nvarchar(30),
                @LotNo nvarchar(120),@LotType varchar(12),@RegisteredBusinessCode nvarchar(120),@BusinessCode nvarchar(120),
                @Uid uniqueidentifier,@ContainerCode nvarchar(80),@Life varchar(24),@PrintKey nvarchar(180);
        SELECT @Site=SiteCode,@OpStatus=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60031,N'Không tìm thấy chứng từ HU.',1;
        IF @OpStatus<>'DRAFT' THROW 60032,N'Chỉ tạo HU đầu ra cho chứng từ DRAFT.',1;
        SELECT @LotSite=SiteCode,@Part=PartNo,@LotNo=LotNo,@LotType=LotType
        FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
        IF @LotSite<>@Site OR @Part IS NULL THROW 60033,N'MaterialLot không thuộc Site của chứng từ.',1;
        SELECT @RegisteredBusinessCode=ProductionLotCode
        FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
        IF @LotType='FG' AND @RegisteredBusinessCode IS NULL
            THROW 60034,N'FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.',1;
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId
            GROUP BY l.MaterialLotId
            HAVING COUNT(DISTINCT ISNULL(c.ProductionLotCode,N''))>1
        )
            THROW 60035,N'Các HU nguồn cùng LOT có ProductionLotCode không thống nhất.',1;
        IF @LotType='FG' AND EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId
              AND ISNULL(c.ProductionLotCode,N'')<>ISNULL(@RegisteredBusinessCode,N'')
        )
            THROW 60036,N'ProductionLotCode trên HU nguồn không khớp đăng ký LOT FG.',1;
        SELECT @BusinessCode=CASE WHEN @LotType='FG' THEN @RegisteredBusinessCode
                                  ELSE COALESCE(MAX(c.ProductionLotCode),@RegisteredBusinessCode) END
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
        WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId;
        SELECT @HandlingUnitId=l.HandlingUnitId,@QrPayload=h.QrPayload
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
        WHERE l.OperationId=@OperationId AND l.[LineNo]=@LineNo AND l.LineRole='OUTPUT'
          AND l.MaterialLotId=@MaterialLotId AND l.PartNo=@Part AND l.Quantity=@Quantity;
        IF @HandlingUnitId IS NOT NULL
        BEGIN
            COMMIT;
            SELECT @HandlingUnitId AS HandlingUnitId,@QrPayload AS QrPayload;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo)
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
            (OperationId,[LineNo],LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity,AddedBy)
        VALUES(@OperationId,@LineNo,'OUTPUT',@HandlingUnitId,@MaterialLotId,@Part,@Quantity,@ActorCode);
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
        DECLARE @Status varchar(12),@Hu bigint,@Life varchar(24),@Key nvarchar(180),@PrintId bigint;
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
                    @SourceDocumentType=N'HU_OPERATION_CANCEL',@SourceDocumentId=@OperationId,@ReturnResult=0;
            END
            ELSE IF ISNULL(@Life,'')<>'VOID'
                THROW 60043,N'HU đầu ra của chứng từ DRAFT đã rời trạng thái CREATED; không thể hủy an toàn.',1;
            FETCH NEXT FROM c INTO @Hu,@Life;
        END;
        CLOSE c; DEALLOCATE c;
        /* A voided output QR must not retain a pending print request. */
        DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
            SELECT p.LabelPrintId
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitLabelPrint p
              ON p.LabelSubjectType='HU' AND p.LabelSubjectId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT' AND p.PrintStatus='REQUESTED';
        OPEN pc;
        FETCH NEXT FROM pc INTO @PrintId;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_HandlingUnit_LabelPrintComplete
                @LabelPrintId=@PrintId,@PrintStatus='CANCELLED';
            FETCH NEXT FROM pc INTO @PrintId;
        END;
        CLOSE pc; DEALLOCATE pc;
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_CANCEL',@value=1;
        UPDATE MES.FVN_HandlingUnitOperation
           SET OperationStatus='CANCELLED',CancelledBy=@ActorCode,CancelledAtUtc=SYSUTCDATETIME(),CancelReason=@CancelReason
        WHERE OperationId=@OperationId AND OperationStatus='DRAFT';
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_CANCEL',@value=0;
        IF @@ROWCOUNT<>1 THROW 60044,N'Chứng từ đã thay đổi đồng thời; không thể hủy.',1;
        COMMIT;
        SELECT OperationId,OperationStatus,CancelledBy,CancelledAtUtc,CancelReason
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_CANCEL',@value=0;
        IF CURSOR_STATUS('local','c')>=0 CLOSE c;
        IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF CURSOR_STATUS('local','pc')>=0 CLOSE pc;
        IF CURSOR_STATUS('local','pc')>-3 DEALLOCATE pc;
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* A HU operation header is append-only; POST/CANCEL transitions must pass through their transactional APIs. */
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_CommandGuard',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HUOperation_CommandGuard;
GO
EXEC(N'
CREATE TRIGGER MES.tr_FVN_HUOperation_CommandGuard
ON MES.FVN_HandlingUnitOperation
AFTER UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM deleted d
        LEFT JOIN inserted i ON i.OperationId=d.OperationId
        WHERE i.OperationId IS NULL
    )
        THROW 60045,N''Không được xóa chứng từ HU; dùng API hủy để bảo toàn lịch sử và QR.'',1;
    IF EXISTS
    (
        SELECT 1 FROM deleted d JOIN inserted i ON i.OperationId=d.OperationId
        WHERE d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
          AND ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_OPERATION_POST'')),0)<>1
    )
        THROW 60046,N''Chỉ usp_FVN_HandlingUnitOperation_Post được ghi sổ chứng từ HU.'',1;
    IF EXISTS
    (
        SELECT 1 FROM deleted d JOIN inserted i ON i.OperationId=d.OperationId
        WHERE d.OperationStatus=''DRAFT'' AND i.OperationStatus=''CANCELLED''
          AND ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_OPERATION_CANCEL'')),0)<>1
    )
        THROW 60047,N''Chỉ usp_FVN_HandlingUnitOperation_Cancel được hủy chứng từ HU.'',1;
    IF EXISTS
    (
        SELECT 1 FROM deleted d JOIN inserted i ON i.OperationId=d.OperationId
        WHERE d.OperationUid<>i.OperationUid OR d.SiteCode<>i.SiteCode
           OR d.OperationType<>i.OperationType OR d.IdempotencyKey<>i.IdempotencyKey
           OR d.CreatedBy<>i.CreatedBy OR d.CreatedAtUtc<>i.CreatedAtUtc
           OR ISNULL(d.Reason,N'''')<>ISNULL(i.Reason,N'''')
           OR ISNULL(d.SourceDocumentType,N'''')<>ISNULL(i.SourceDocumentType,N'''')
           OR ISNULL(d.SourceDocumentId,-1)<>ISNULL(i.SourceDocumentId,-1)
           OR ISNULL(d.SourceDocumentLineId,-1)<>ISNULL(i.SourceDocumentLineId,-1)
    )
        THROW 60048,N''Thông tin định danh chứng từ HU là bất biến sau khi tạo.'',1;
    IF EXISTS
    (
        SELECT 1 FROM deleted d JOIN inserted i ON i.OperationId=d.OperationId
        WHERE
          (ISNULL(d.PostedBy,N'''')<>ISNULL(i.PostedBy,N'''')
           OR ISNULL(d.PostedAtUtc,CONVERT(datetime2(3),''19000101''))<>ISNULL(i.PostedAtUtc,CONVERT(datetime2(3),''19000101'')))
          AND NOT (d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
                   AND ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_OPERATION_POST'')),0)=1)
    )
        THROW 60049,N''Thông tin ghi sổ chỉ được cập nhật qua API POST.'',1;
    IF EXISTS
    (
        SELECT 1 FROM deleted d JOIN inserted i ON i.OperationId=d.OperationId
        WHERE
          (ISNULL(d.CancelledBy,N'''')<>ISNULL(i.CancelledBy,N'''')
           OR ISNULL(d.CancelReason,N'''')<>ISNULL(i.CancelReason,N'''')
           OR ISNULL(d.CancelledAtUtc,CONVERT(datetime2(3),''19000101''))<>ISNULL(i.CancelledAtUtc,CONVERT(datetime2(3),''19000101'')))
          AND NOT (d.OperationStatus=''DRAFT'' AND i.OperationStatus=''CANCELLED''
                   AND ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_OPERATION_CANCEL'')),0)=1)
    )
        THROW 60050,N''Thông tin hủy chỉ được cập nhật qua API CANCEL.'',1;
END;');
GO

/* A posted component receipt is the stock-entry boundary for a component tem HU. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
GO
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

IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly
    ON MES.FVN_ComponentReceiptHandlingUnitAllocation
    AFTER UPDATE,DELETE
    AS
    BEGIN
        SET NOCOUNT ON;
        THROW 60068,N''Lịch sử phân bổ receipt-HU là append-only; không được sửa/xóa.'',1;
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
        SELECT 1 FROM inserted i
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=i.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p
            WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=h.HandlingUnitId
            ORDER BY p.LabelPrintId DESC
        ) latest
        WHERE i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
          AND h.QrPayload LIKE N''FVN-HU:%'' AND ISNULL(latest.PrintStatus,'''')<>''PRINTED''
    )
        THROW 60077,N''Không được xuất HU FVN-HU vào WIP khi lượt in tem mới nhất chưa PRINTED; hãy in/in lại tem.'',1;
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
        HAVING (SELECT ISNULL(SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') THEN e.Quantity ELSE -e.Quantity END),0)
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
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-ISSUE-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''RESERVED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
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
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-NG-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''HOLD'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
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
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
            END
            ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            BEGIN
                SET @Key=N''M300-CONSUME-''+CONVERT(nvarchar(20),@Event);
                EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''CONSUMED'',''STATUS_CORRECTED'',@Key,@Actor,
                    NULL,NULL,N''HU_MATERIAL_EVENT'',@Event,0;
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
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted WHERE AllocationStatus=''POSTED'' AND InventoryTransactionId IS NULL)
        THROW 60099,N''Delivery allocation POSTED phải có InventoryTransactionId; không được bỏ qua bút toán ISSUE canonical.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=s.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p
            WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=h.HandlingUnitId
            ORDER BY p.LabelPrintId DESC
        ) latest
        WHERE i.AllocationStatus=''POSTED'' AND h.QrPayload LIKE N''FVN-HU:%''
          AND ISNULL(latest.PrintStatus,'''')<>''PRINTED''
    )
        THROW 60078,N''Không được giao HU FVN-HU khi lượt in tem mới nhất chưa PRINTED; hãy in/in lại tem.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
        WHERE i.AllocationStatus=''POSTED'' AND s.HandlingUnitId IS NOT NULL
          AND s.ScanQty<>c.PackedQty
    )
        THROW 60071,N''Giai đoạn 1: giao hàng phải xuất toàn bộ HU; cần tách HU/QR trước khi giao một phần.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
        WHERE i.AllocationStatus=''POSTED'' AND s.HandlingUnitId IS NOT NULL
          AND ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_DELIVERY_CONFIRM'')),0)<>1
          AND (ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                       WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''POSTED''),0)<>c.PackedQty
               OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                         WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''ALLOCATED'')
               OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                          WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''POSTED'')
                   AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''CANCELLED'')))
    )
        THROW 60072,N''Tổng phân bổ giao hàng POSTED phải bằng toàn bộ số lượng của HU.'',1;
    DECLARE @Scan bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT s.DeliveryScanId,s.HandlingUnitId,N''MES-DELIVERY''
        FROM inserted i
        LEFT JOIN deleted d ON d.DeliveryScanId=i.DeliveryScanId
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        WHERE i.AllocationStatus=''POSTED'' AND ISNULL(d.AllocationStatus,'''')<>''POSTED''
          AND s.HandlingUnitId IS NOT NULL
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation pending
                         WHERE pending.DeliveryScanId=s.DeliveryScanId
                           AND pending.AllocationStatus IN(''ALLOCATED'',''CANCELLED''));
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
                NULL,NULL,N''DELIVERY_SCAN'',@Scan,0;
        ELSE IF @Life=''LEGACY_UNCLASSIFIED''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''SHIPPED'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''DELIVERY_SCAN'',@Scan,0;
        ELSE IF ISNULL(@Life,'''')<>''SHIPPED''
            THROW 60070,N''Chỉ HU IN_STOCK/RESERVED mới được xuất hàng; HU chưa phân loại phải được đối soát.'',1;
        FETCH NEXT FROM c INTO @Scan,@Hu,@Actor;
    END;
    CLOSE c; DEALLOCATE c;
END;');
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
    THROW 60076,N'Thiếu MES.usp_FVN_Delivery_Confirm từ migration 141; không thể gia cố xác nhận giao hàng.',1;
GO

/* Delivery confirmation posts allocations one row at a time. Defer the whole-HU total check
   inside this atomic command, then verify the complete scan before commit. */
ALTER PROCEDURE MES.usp_FVN_Delivery_Confirm
    @DeliverySessionId uniqueidentifier,
    @ConfirmedBy nvarchar(128),
    @AllowPartial bit=1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@ConfirmedBy)),N'') IS NULL
        THROW 58440,N'DeliverySessionId and confirmer are required.',1;

    DECLARE @Status varchar(20),@CanConfirm bit,
            @AllocationId bigint,@LineId bigint,@SiteCode nvarchar(30),
            @PartNo nvarchar(100),@LotId bigint,@LocationNo nvarchar(100),
            @StockState varchar(16),@Qty decimal(19,6),@TxnId bigint,
            @SessionReference nvarchar(100)=CONVERT(nvarchar(36),@DeliverySessionId),
            @IdempotencyKey nvarchar(180),@RowsPosted int=0;

    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status=SessionStatus
        FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId;
        IF @Status IS NULL THROW 58441,N'Delivery session was not found.',1;
        IF @Status='CONFIRMED'
        BEGIN
            COMMIT TRANSACTION;
            SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
                   COUNT(*) AS PostedAllocationCount
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED';
            SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
                   AllocatedQty,InventoryTransactionId,PostedAtUtc
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            ORDER BY DeliveryAllocationId;
            RETURN;
        END;

        EXEC MES.usp_FVN_Delivery_Preflight
            @DeliverySessionId=@DeliverySessionId,
            @CanConfirm=@CanConfirm OUTPUT,
            @EmitDetails=0,
            @AllowPartial=@AllowPartial;
        IF ISNULL(@CanConfirm,0)=0
            THROW 58442,N'Delivery preflight failed. Read preflight issues before confirming.',1;

        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=1;
        DECLARE AllocationCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DeliveryAllocationId,DeliverySessionLineId,SiteCode,PartNo,
                   MaterialLotId,LocationNo,StockState,AllocatedQty
            FROM MES.FVN_DeliveryAllocation WITH(UPDLOCK,HOLDLOCK)
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            ORDER BY DeliveryAllocationId;
        OPEN AllocationCursor;
        FETCH NEXT FROM AllocationCursor INTO
            @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;
        WHILE @@FETCH_STATUS=0
        BEGIN
            UPDATE MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
               SET ReservedQty=ReservedQty-@Qty,UpdatedAtUtc=SYSUTCDATETIME()
            WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId
              AND LocationNo=@LocationNo AND StockState=@StockState
              AND ReservedQty>=@Qty AND OnHandQty>=@Qty;
            IF @@ROWCOUNT<>1
                THROW 58443,N'Allocation reservation is missing or insufficient at confirmation.',1;

            SET @IdempotencyKey=N'DELIVERY:'+CONVERT(nvarchar(36),@DeliverySessionId)
                                +N':ALLOC:'+CONVERT(nvarchar(20),@AllocationId);
            SET @TxnId=NULL;
            EXEC dbo.usp_FVN_PCTP_PostStockMovementByLocation
                @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@LotId,
                @MovementType='ISSUE',@Quantity=@Qty,@ReferenceType='DELIVERY',
                @IdempotencyKey=@IdempotencyKey,@ActorCode=@ConfirmedBy,
                @InventoryTransactionId=@TxnId OUTPUT,@FromLocationNo=@LocationNo,
                @FromStockState=@StockState,@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL;
            IF @TxnId IS NULL
                THROW 58444,N'Canonical ISSUE did not return InventoryTransactionId.',1;

            UPDATE MES.FVN_DeliveryAllocation
               SET AllocationStatus='POSTED',InventoryTransactionId=@TxnId,PostedAtUtc=SYSUTCDATETIME()
            WHERE DeliveryAllocationId=@AllocationId AND DeliverySessionId=@DeliverySessionId
              AND AllocationStatus='ALLOCATED';
            IF @@ROWCOUNT<>1
                THROW 58445,N'Allocation status changed during confirmation.',1;
            SET @RowsPosted=@RowsPosted+1;
            FETCH NEXT FROM AllocationCursor INTO
                @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;
        END;
        CLOSE AllocationCursor;
        DEALLOCATE AllocationCursor;

        /* All rows are now posted. A HU scan must be fully allocated before lifecycle becomes SHIPPED. */
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_DeliveryScan s
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
            WHERE s.DeliverySessionId=@DeliverySessionId AND s.HandlingUnitId IS NOT NULL
              AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                         WHERE a.DeliveryScanId=s.DeliveryScanId)
              AND (s.ScanQty<>c.PackedQty
                   OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0)<>c.PackedQty
                   OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                             WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED')
                   OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
                       AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                  WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED')))
        )
            THROW 60074,N'Xác nhận giao hàng chưa phân bổ đủ toàn bộ số lượng của HU.',1;
        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=0;

        UPDATE s
           SET ShippedQty=s.ShippedQty+x.PostedQty,
               LineStatus=CASE WHEN s.ShippedQty+x.PostedQty>=s.RequiredQty THEN 'SHIPPED' ELSE 'PARTIAL' END
        FROM MES.FVN_DeliverySessionLine s
        INNER JOIN
        (
            SELECT DeliverySessionLineId,SUM(AllocatedQty) AS PostedQty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            GROUP BY DeliverySessionLineId
        ) x ON x.DeliverySessionLineId=s.DeliverySessionLineId
        WHERE s.DeliverySessionId=@DeliverySessionId;

        UPDATE MES.FVN_DeliveryScan
           SET ScanStatus='POSTED'
        WHERE DeliverySessionId=@DeliverySessionId AND ScanStatus='ALLOCATED'
          AND NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_DeliveryAllocation a
              WHERE a.DeliverySessionId=@DeliverySessionId
                AND a.DeliveryScanId=MES.FVN_DeliveryScan.DeliveryScanId
                AND a.AllocationStatus<>'POSTED'
          );
        UPDATE MES.FVN_DeliverySession
           SET SessionStatus='CONFIRMED',ClosedBy=@ConfirmedBy,ClosedAtUtc=SYSUTCDATETIME()
        WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='PREPARING';
        IF @@ROWCOUNT<>1
            THROW 58446,N'Delivery session state changed before final confirmation.',1;

        COMMIT TRANSACTION;
        SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
               @RowsPosted AS PostedAllocationCount;
        SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
               AllocatedQty,InventoryTransactionId,PostedAtUtc
        FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
        ORDER BY DeliveryAllocationId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=0;
        IF CURSOR_STATUS('local','AllocationCursor')>=0 CLOSE AllocationCursor;
        IF CURSOR_STATUS('local','AllocationCursor')>-3 DEALLOCATE AllocationCursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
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
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted WHERE ReceiptStatus=''POSTED'' AND InventoryTransactionId IS NULL)
        THROW 60099,N''FG receipt POSTED phải có InventoryTransactionId; không được bỏ qua bút toán nhập kho canonical.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p
            WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=h.HandlingUnitId
            ORDER BY p.LabelPrintId DESC
        ) latest
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND h.QrPayload LIKE N''FVN-HU:%'' AND ISNULL(latest.PrintStatus,'''')<>''PRINTED''
    )
        THROW 60079,N''Không được nhập FG HU FVN-HU khi lượt in tem mới nhất chưa PRINTED.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND i.Qty<>c.PackedQty
    )
        THROW 60055,N''Giai đoạn 1: phải tách carton thành HU/QR riêng trước khi nhập một phần số lượng.'',1;
    DECLARE @Receipt bigint,@Hu bigint,@Life varchar(24),@Actor nvarchar(128),@Key nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ReceiptId,ct.HandlingUnitId,
               COALESCE(NULLIF(i.PostedBy,N''''),NULLIF(i.CreatedBy,N''''),N''MES-FG-RECEIPT'')
        FROM inserted i
        LEFT JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=i.CartonId
        WHERE i.ReceiptStatus=''POSTED'' AND i.InventoryTransactionId IS NOT NULL
          AND (d.ReceiptId IS NULL OR ISNULL(d.ReceiptStatus,'''')<>''POSTED'' OR d.InventoryTransactionId IS NULL);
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
                NULL,NULL,N''FG_RECEIPT'',@Receipt,0;
            SET @Life=''AWAITING_RECEIPT'';
        END
        IF @Life=''LEGACY_UNCLASSIFIED''
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-CLASSIFY'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''STATUS_CORRECTED'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt,0;
        END
        ELSE IF @Life IN(''AWAITING_RECEIPT'',''CREATED'',''IN_STOCK'')
        BEGIN
            SET @Key=N''M300-FG-''+CONVERT(nvarchar(20),@Receipt)+N''-POSTED'';
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''IN_STOCK'',''RECEIVED_INTO_STOCK'',@Key,@Actor,
                NULL,NULL,N''FG_RECEIPT'',@Receipt,0;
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
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line,0;
        ELSE IF @Disposition IN(''SCRAP'',''RETURN_SUPPLIER'') AND @Life=''HOLD''
            EXEC MES.usp_FVN_HandlingUnit_Transition @Hu,''VOID'',''VOIDED'',@Key,@Actor,
                NULL,NULL,N''COMPONENT_NG_RETURN_LINE'',@Line,0;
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
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLot cl
        WHERE cl.ReceivedQty>0 AND cl.ReceivedQty<cl.IssuedQty
          AND NOT EXISTS
          (
              SELECT 1
              FROM MES.FVN_HandlingUnit h
              JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
              JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
              WHERE h.SiteCode=cl.SiteCode AND h.QrPayload=cl.QrPayload
                AND l.LifecycleState='AWAITING_RECEIPT'
                AND c.MaterialLotId=cl.MaterialLotId AND c.PartNo=cl.PartNo
                AND c.PackedQty=cl.IssuedQty-cl.ReceivedQty
          )) AS PartialComponentLotReceiptCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentReceiptLine r
        WHERE r.InventoryTransactionId IS NOT NULL
          AND
          (
              r.ReceivedHandlingUnitId IS NULL
              OR NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                            WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId)
              OR NOT EXISTS
              (
                  SELECT 1
                  FROM MES.FVN_HandlingUnit h
                  JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
                       AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo
                  JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                  WHERE h.HandlingUnitId=r.ReceivedHandlingUnitId AND h.SiteCode=r.SiteCode
                    AND c.PackedQty=r.ReceivedQty AND l.LifecycleState='IN_STOCK'
              )
          )) AS ComponentReceiptWithoutHuCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        WHERE a.SplitMode='PARTIAL'
          AND NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
              WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=a.ReceivedHandlingUnitId
                AND p.PrintStatus='PRINTED'
          )) AS ComponentReceiptPartialPrintUnresolvedCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputReceipt r
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
        WHERE r.ReceiptStatus='POSTED' AND r.Qty<>c.PackedQty) AS FgReceiptQtyMismatchCount,
       (SELECT COUNT_BIG(*) FROM
        (
            SELECT e.HandlingUnitId,c.PackedQty
            FROM MES.FVN_HandlingUnitMaterialEvent e
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=e.HandlingUnitId
            GROUP BY e.HandlingUnitId,c.PackedQty
            HAVING SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN e.Quantity ELSE 0 END)<>c.PackedQty
                OR SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty)
                OR SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty)
        ) q) AS PartialWipOrNgHuCount,
       (SELECT COUNT_BIG(*) FROM
        (
            SELECT DISTINCT s.HandlingUnitId
            FROM MES.FVN_DeliveryAllocation a
            JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
            LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=s.HandlingUnitId
            WHERE a.AllocationStatus='POSTED' AND s.HandlingUnitId IS NOT NULL
              AND ISNULL(l.LifecycleState,'')<>'SHIPPED'
        ) q) AS PostedDeliveryNotShippedCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation a
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
        WHERE s.HandlingUnitId IS NOT NULL AND a.AllocationStatus='ALLOCATED'
       ) AS PendingDeliveryHuAllocationCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnit h
        JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) p.PrintStatus
            FROM MES.FVN_HandlingUnitLabelPrint p
            WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId
            ORDER BY p.LabelPrintId DESC
        ) latest
        WHERE h.QrPayload LIKE N'FVN-HU:%'
          AND l.LifecycleState IN('CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','HOLD')
          AND ISNULL(latest.PrintStatus,'')<>'PRINTED'
       ) AS UnresolvedGeneratedHuPrintCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryScan s
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
        WHERE s.HandlingUnitId IS NOT NULL
          AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                     WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
          AND (s.ScanQty<>c.PackedQty
               OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                          WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0)<>c.PackedQty
               OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                         WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED')
               OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                          WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
                   AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED')))
       ) AS PostedDeliveryPartialHuCount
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
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_ComponentLot cl
            WHERE cl.ReceivedQty>0 AND cl.ReceivedQty<cl.IssuedQty
              AND NOT EXISTS
              (
                  SELECT 1
                  FROM MES.FVN_HandlingUnit h
                  JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                  JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
                  WHERE h.SiteCode=cl.SiteCode AND h.QrPayload=cl.QrPayload
                    AND l.LifecycleState='AWAITING_RECEIPT'
                    AND c.MaterialLotId=cl.MaterialLotId AND c.PartNo=cl.PartNo
                    AND c.PackedQty=cl.IssuedQty-cl.ReceivedQty
              )
        )
            THROW 60088,N'Còn component LOT nhận một phần nhưng HU nguồn AWAITING_RECEIPT không khớp số lượng còn lại.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine r
                  WHERE r.InventoryTransactionId IS NOT NULL
                    AND
                    (
                        r.ReceivedHandlingUnitId IS NULL
                        OR NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                                      WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId)
                        OR NOT EXISTS
                        (
                            SELECT 1
                            FROM MES.FVN_HandlingUnit h
                            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
                                 AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo
                            JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                            WHERE h.HandlingUnitId=r.ReceivedHandlingUnitId AND h.SiteCode=r.SiteCode
                              AND c.PackedQty=r.ReceivedQty AND l.LifecycleState='IN_STOCK'
                        )
                    ))
            THROW 60091,N'Còn dòng nhận linh kiện đã ghi sổ nhưng mapping/audit HU nhận không khớp Site, LOT, số lượng hoặc lifecycle.',1;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
            WHERE a.SplitMode='PARTIAL'
              AND NOT EXISTS
              (
                  SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
                  WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=a.ReceivedHandlingUnitId
                    AND p.PrintStatus='PRINTED'
              )
        )
            THROW 60096,N'Còn HU sinh từ nhận một phần chưa có tem ORIGINAL/REPRINT in thành công; cần in lại/hoàn tất trước cutover.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt r
                  JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
                  JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
                  WHERE r.ReceiptStatus='POSTED' AND r.Qty<>c.PackedQty)
            THROW 60092,N'Còn phiếu nhập FG nhận lệch số lượng carton; cần tách HU và đối soát.',1;
        IF EXISTS
        (
            SELECT 1 FROM
            (
                SELECT e.HandlingUnitId,c.PackedQty
                FROM MES.FVN_HandlingUnitMaterialEvent e
                JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=e.HandlingUnitId
                GROUP BY e.HandlingUnitId,c.PackedQty
                HAVING SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN e.Quantity ELSE 0 END)<>c.PackedQty
                    OR SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty)
                    OR SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty)
            ) q
        )
            THROW 60093,N'Còn HU có lịch sử WIP/NG dùng một phần; phải tách hoặc đối soát trước cutover.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                  JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
                  LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=s.HandlingUnitId
                  WHERE a.AllocationStatus='POSTED' AND s.HandlingUnitId IS NOT NULL
                    AND ISNULL(l.LifecycleState,'')<>'SHIPPED')
            THROW 60094,N'Còn giao dịch giao hàng POSTED nhưng lifecycle HU chưa SHIPPED.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan s
                  JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
                  WHERE s.HandlingUnitId IS NOT NULL
                    AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                               WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
                    AND (s.ScanQty<>c.PackedQty
                         OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                                    WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0)<>c.PackedQty
                         OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                   WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED')
                         OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                    WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
                             AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                        WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED')))
            THROW 60073,N'Còn giao dịch giao hàng POSTED không xuất đủ toàn bộ số lượng HU; cần tách HU và đối soát.',1;
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnit h
            JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
            OUTER APPLY
            (
                SELECT TOP(1) p.PrintStatus
                FROM MES.FVN_HandlingUnitLabelPrint p
                WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId
                ORDER BY p.LabelPrintId DESC
            ) latest
            WHERE h.QrPayload LIKE N'FVN-HU:%'
              AND l.LifecycleState IN('CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','HOLD')
              AND ISNULL(latest.PrintStatus,'')<>'PRINTED'
        )
            THROW 60075,N'Còn HU FVN-HU đang hoạt động có yêu cầu in tem mới nhất chưa PRINTED; hoàn tất in hoặc in lại tem trước cutover.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                  WHERE a.AllocationStatus='POSTED' AND a.InventoryTransactionId IS NULL)
           OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt r
                     WHERE r.ReceiptStatus='POSTED' AND r.InventoryTransactionId IS NULL)
            THROW 60099,N'Còn giao dịch giao hàng/nhập FG POSTED nhưng thiếu InventoryTransactionId canonical.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                  JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
                  WHERE s.HandlingUnitId IS NOT NULL AND a.AllocationStatus='ALLOCATED')
            THROW 60089,N'Còn dòng phân bổ giao hàng HU ở trạng thái ALLOCATED; hoàn tất hoặc hủy phiên giao trước cutover.',1;
        EXEC MES.usp_FVN_HandlingUnit_SetLegacyTransformMode @Mode='BLOCK',@ActorCode=@ActorCode;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='LEGACY_HU_TRANSFORM_MODE' AND FlagValue='BLOCK')
            THROW 60095,N'Không khóa được legacy transform mode ở BLOCK; không kích hoạt Phase 1.',1;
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

/* Dedicated, auditable backfill path for pre-224 component tems.
   It deliberately does not fabricate a receipt-line/allocation row. New receipts must use
   usp_FVN_ComponentLot_SyncTemHandlingUnit with the real ComponentReceiptLineId. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit
    @ComponentLotId bigint,
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60071,N'Legacy tem backfill phải chạy trong transaction riêng.',1;
    IF @ComponentLotId IS NULL OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 60072,N'ComponentLotId và Actor là bắt buộc.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @Qty decimal(19,6),@IssuedQty decimal(19,6),@HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),
            @ContentQty decimal(19,6),@ContentLot bigint,@ContentPart nvarchar(100),
            @ContentRows bigint,@HuLifecycle varchar(24),
            @LotReceivedTotal decimal(19,6),@LotOnHandTotal decimal(19,6),@Lock int;
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,
           @Qr=c.QrPayload,@MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @Qty=c.ReceivedQty,@IssuedQty=c.IssuedQty
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId AND c.Status IN('RECEIVED','PARTIALLY_RECEIVED');
    IF @Site IS NULL THROW 60073,N'Không tìm thấy component tem hợp lệ để backfill.',1;
    IF @Qty IS NULL OR @Qty<=0 OR @Qty>@IssuedQty OR @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL
        THROW 60074,N'Tem cũ thiếu LOT/Part/MaterialLot hoặc ReceivedQty hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@Qr)),N'') IS NULL OR LEN(@Qr)>120
        THROW 60075,N'QR tem cũ rỗng hoặc vượt giới hạn 120 ký tự.',1;

    /* The old tem-level flow cannot prove each tem's remaining PART/WIP quantity
       after any issue. Backfill only when the complete LOT is still physically
       intact and no issue history exists; mirror the diagnostic's conservative rule. */
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentIssueLine WHERE MaterialLotId=@MaterialLotId)
        THROW 60078,N'LOT đã có lịch sử xuất linh kiện; không thể suy ra tồn riêng từng tem để backfill.',1;

    SELECT @LotReceivedTotal=SUM(c.ReceivedQty)
    FROM MES.FVN_ComponentLot c
    WHERE c.MaterialLotId=@MaterialLotId AND c.Status<>'CANCELLED';

    SELECT @LotOnHandTotal=SUM(b.OnHandQty)
    FROM MES.FVN_InventoryBalance b
    WHERE b.SiteCode=@Site AND b.PartNo=@Part AND b.MaterialLotId=@MaterialLotId;

    IF ISNULL(@LotOnHandTotal,0)<ISNULL(@LotReceivedTotal,0)
        THROW 60079,N'Tồn LOT hiện tại thấp hơn tổng số lượng tem đã nhận; cần đối soát thủ công trước backfill.',1;

    DECLARE @Resource nvarchar(255)=N'FVN_LegacyTemBackfill:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60076,N'Không khóa được QR tem cũ để backfill.',1;

    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;
    IF @HuId IS NOT NULL
    BEGIN
        SELECT @ContentRows=COUNT_BIG(*),
               @ContentQty=MAX(PackedQty),@ContentLot=MAX(MaterialLotId),@ContentPart=MAX(PartNo)
        FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HuId;

        SELECT @HuLifecycle=LifecycleState
        FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HuId;

        IF @HuSite<>@Site OR @HuStatus<>'SEALED' OR @ContentRows<>1
           OR @ContentLot<>@MaterialLotId OR @ContentPart<>@Part OR @ContentQty<>@Qty
           OR ISNULL(@HuLifecycle,'')<>'IN_STOCK'
            THROW 60077,N'QR tem đã gắn HU nhưng Site/physical status/content/lifecycle không khớp; cần đối soát thủ công.',1;
        RETURN;
    END;

    INSERT MES.FVN_HandlingUnit
        (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
    VALUES(@Site,LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80),
           @Qr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
    SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());

    INSERT MES.FVN_HandlingUnitContent
        (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
    VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Qty,@Actor);

    DECLARE @LegacyTemKey nvarchar(200);
    SET @LegacyTemKey=N'M300-LEGACY-TEM-'+CONVERT(nvarchar(20),@ComponentLotId);
    EXEC MES.usp_FVN_HandlingUnit_Transition
        @HandlingUnitId=@HuId,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
        @IdempotencyKey=@LegacyTemKey,
        @ActorCode=@Actor,@SourceDocumentType=N'LEGACY_COMPONENT_TEM',
        @SourceDocumentId=@ComponentLotId,@ReturnResult=0;
END;
GO

IF OBJECT_ID(N'MES.tr_FVN_HUOperation_CommandGuard',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NULL
 THROW 60090,N'Thiếu đối tượng sau khi cài migration 300.',1;
IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
 THROW 60097,N'Thiếu cột mapping HU nhận trên FVN_ComponentReceiptLine.',1;
IF NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition') AND name=N'@ReturnResult')
 OR NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post') AND name=N'@LabelTemplateCode')
 OR NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post') AND name=N'@LabelTemplateVersion')
 OR NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit') AND name=N'@ReceiptLineId')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P')) NOT LIKE N'%@ReceiptLineId=@ReceiptLineId%'
 THROW 60098,N'Thiếu tham số API hoặc receipt-post chưa truyền ComponentReceiptLineId vào helper HU.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('300',N'Phase 1 HU APIs, single-lot safety, lifecycle integrations, reconciliation and cutover gate');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO
