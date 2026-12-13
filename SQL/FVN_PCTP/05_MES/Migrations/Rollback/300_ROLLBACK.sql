/* Rollback 300 is permitted only before Phase 1 APIs or lifecycle integrations have written business data.
   The read-only legacy-evidence and WIP projection views are intentionally retained because they are compatible
   with migration 192/298 and preserve NG_RETURN / REPLACEMENT_ISSUE visibility. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60095,N'Chỉ rollback trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
   AND OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60096,N'Migration 300 chưa được ghi nhận và cũng không có đối tượng để rollback.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60097,N'Thiếu bảng Phase1Control; cần kiểm tra migration 300 đã chạy một phần.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE PhaseStatus='ACTIVE')
    THROW 60098,N'Phase 1 đã ACTIVE; không rollback, chỉ được migration tiến về phía trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey LIKE N'M300-%')
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE AddedBy IS NOT NULL)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation o
            CROSS JOIN MES.FVN_HandlingUnitPhase1Control c
            WHERE o.CreatedAtUtc>=c.UpdatedAtUtc)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey LIKE N'M300-HU-ORIGINAL-%')
    THROW 60099,N'Migration 300 đã phát sinh chứng từ/tem/lifecycle event; không rollback để tránh mất dấu vết.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnit_LifecycleBaseline;

    EXEC(N'ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post
 @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(500),
 @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
 @IdempotencyKey nvarchar(180),@ReceivedAtUtc datetime2(3)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL THROW 53220,''SiteCode is required.'',1;
 IF NULLIF(LTRIM(RTRIM(@ReceiptNo)),N'''') IS NULL THROW 53221,''ReceiptNo is required.'',1;
 IF NULLIF(LTRIM(RTRIM(@QrPayload)),N'''') IS NULL THROW 53222,''QR payload is required.'',1;
 IF @Quantity<=0 THROW 53223,''Receive quantity must be positive.'',1;
 IF @TargetSlotId IS NULL OR @TargetSlotId<=0 THROW 53224,''Target Slot is required.'',1;
 IF NULLIF(LTRIM(RTRIM(@ReceivedBy)),N'''') IS NULL THROW 53225,''ReceivedBy is required.'',1;
 IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL THROW 53226,''IdempotencyKey is required.'',1;
 SET @ReceivedAtUtc=ISNULL(@ReceivedAtUtc,SYSUTCDATETIME());
/* Replay of an already-posted request returns the original document; the same key with different content is rejected. */
IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
BEGIN
 IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
 BEGIN
  SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
  RETURN;
 END;
 THROW 53233,''This IdempotencyKey was already used by a different receiving request.'',1;
END;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @ComponentLotId bigint,@MaterialLotId bigint,@PartNo nvarchar(100),
   @LotSite nvarchar(30),@IssuedQty decimal(18,3),@ReceivedQty decimal(18,3),
   @ReceiptId bigint,@ReceiptLineId bigint,@TxnId bigint,@SlotId int,@POId bigint;
  SELECT @ComponentLotId=ComponentLotId,@MaterialLotId=MaterialLotId,
   @PartNo=PartNo,@LotSite=SiteCode,@IssuedQty=IssuedQty,@ReceivedQty=ReceivedQty
  FROM MES.FVN_ComponentLot WITH(UPDLOCK,HOLDLOCK)
  WHERE QrPayload=@QrPayload AND Status IN(''ISSUED'',''PARTIALLY_RECEIVED'');
  IF @ComponentLotId IS NULL
  BEGIN
   IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
   BEGIN
    COMMIT TRANSACTION;
    SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
    RETURN;
   END;
   THROW 53227,''QR is not a valid active MES component LOT label.'',1;
  END;
  IF @LotSite<>@SiteCode THROW 53228,''QR SiteCode does not match receiving site.'',1;
  IF @MaterialLotId IS NULL THROW 53229,''Component LOT is not linked to canonical MES MaterialLot.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
  BEGIN
   IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey AND SiteCode=@SiteCode AND QrPayload=@QrPayload AND ReceivedQty=@Quantity)
   BEGIN
    COMMIT TRANSACTION;
    SELECT TOP (1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,ComponentLotId,MaterialLotId,ReceivedQty
  FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
    RETURN;
   END;
   THROW 53233,''This IdempotencyKey was already used by a different receiving request.'',1;
  END;
  IF @ReceivedQty+@Quantity>@IssuedQty
   THROW 53230,''Receive quantity exceeds the remaining issued quantity.'',1;
  
  SELECT @POId=h.PurchaseOrderId
  FROM MES.FVN_ComponentPurchaseOrder h
  JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=h.PurchaseOrderId
  WHERE l.PurchaseOrderLineId=(SELECT PurchaseOrderLineId FROM MES.FVN_ComponentLot WHERE ComponentLotId=@ComponentLotId);

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@SiteCode AND SlotId=@TargetSlotId AND IsPrimary=1 AND IsActive=1)
   THROW 53232,''Target Slot has no active primary MES location mapping for this Site.'',1;

  SELECT @ReceiptId=ComponentReceiptId FROM MES.FVN_ComponentReceipt WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND ReceiptNo=@ReceiptNo;
  IF @ReceiptId IS NULL
  BEGIN
   INSERT MES.FVN_ComponentReceipt(SiteCode,ReceiptNo,ReceivedAtUtc,ReceivedBy,Status)
   VALUES(@SiteCode,@ReceiptNo,@ReceivedAtUtc,@ReceivedBy,''POSTED'');
   SET @ReceiptId=SCOPE_IDENTITY();
  END;

  INSERT MES.FVN_ComponentReceiptLine(ComponentReceiptId,ComponentLotId,MaterialLotId,
   SiteCode,PartNo,ReceivedQty,TargetSlotId,IdempotencyKey,QrPayload,ReceivedAtUtc)
  VALUES(@ReceiptId,@ComponentLotId,@MaterialLotId,@SiteCode,@PartNo,@Quantity,
   @TargetSlotId,@IdempotencyKey,@QrPayload,@ReceivedAtUtc);
  SET @ReceiptLineId=SCOPE_IDENTITY();

  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@MaterialLotId,
   @MovementType=''RECEIPT'',@Quantity=@Quantity,@ReferenceType=''COMPONENT_PO_RECEIPT'',
   @IdempotencyKey=@IdempotencyKey,@ActorCode=@ReceivedBy,
   @InventoryTransactionId=@TxnId OUTPUT,@ToSlotId=@TargetSlotId,
   @ToStockState=''AVAILABLE'',@ReferenceNo=@ReceiptNo,
   @ReferenceLineNo=@ReceiptLineId,@TransactionAtUtc=@ReceivedAtUtc;

  UPDATE MES.FVN_ComponentReceiptLine SET InventoryTransactionId=@TxnId
   WHERE ComponentReceiptLineId=@ReceiptLineId;
  UPDATE MES.FVN_ComponentLot SET ReceivedQty=ReceivedQty+@Quantity,
   Status=CASE WHEN ReceivedQty+@Quantity>=IssuedQty THEN ''RECEIVED'' ELSE ''PARTIALLY_RECEIVED'' END
   WHERE ComponentLotId=@ComponentLotId;
  UPDATE MES.FVN_MaterialLot SET LotStatus=''AVAILABLE''
   WHERE MaterialLotId=@MaterialLotId AND LotStatus IN(''BLOCKED'',''RECEIVED'');
  UPDATE l SET ReceivedQty=l.ReceivedQty+@Quantity
   FROM MES.FVN_ComponentPurchaseOrderLine AS l
   JOIN MES.FVN_ComponentLot AS c ON c.PurchaseOrderLineId=l.PurchaseOrderLineId
   WHERE c.ComponentLotId=@ComponentLotId;
  /* 220: header status counts short-closed quantity (ReceivedQty + ShortClosedQty >= OrderQty). */
  EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId=@POId,@ActorCode=@ReceivedBy;
  /* 224: every received tem is a sealed carton whose QR is the printed tem QR (FVN1|LOT|TEM), so issue / consumption / NG return scan the tem itself. */
  EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId=@ComponentLotId,@Quantity=@Quantity,@Actor=@ReceivedBy;
  COMMIT TRANSACTION;
  SELECT @ReceiptId AS ComponentReceiptId,@ReceiptLineId AS ComponentReceiptLineId,
   @TxnId AS InventoryTransactionId,@ComponentLotId AS ComponentLotId,
   @MaterialLotId AS MaterialLotId,@Quantity AS ReceivedQty;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH;
END;');
    EXEC(N'ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Transition
    @HandlingUnitId bigint,@ToState varchar(24),@EventType varchar(32),@IdempotencyKey nvarchar(180),@ActorCode nvarchar(128),
    @OperationId bigint=NULL,@OperationLineId bigint=NULL,@SourceDocumentType nvarchar(60)=NULL,@SourceDocumentId bigint=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
        THROW 59740,N''IdempotencyKey và ActorCode là bắt buộc.'',1;
    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    IF @own=1 BEGIN TRAN;
    BEGIN TRY
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HandlingUnitId) THROW 59741,N''Không tìm thấy HU.'',1;
        DECLARE @ev bigint,@evHu bigint,@evTo varchar(24),@evType varchar(32);
        SELECT @ev=LifecycleEventId,@evHu=HandlingUnitId,@evTo=ToState,@evType=EventType
        FROM MES.FVN_HandlingUnitLifecycleEvent WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey;
        IF @ev IS NOT NULL
        BEGIN
            IF @evHu<>@HandlingUnitId OR @evTo<>@ToState OR @evType<>@EventType
                THROW 59742,N''IdempotencyKey đã dùng cho thao tác khác.'',1;
        END
        ELSE
        BEGIN
            DECLARE @from varchar(24)=(SELECT LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HandlingUnitId);
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                          WHERE FromState=ISNULL(@from,''NONE'') AND ToState=@ToState AND EventType=@EventType)
                THROW 59743,N''Chuyển trạng thái HU không hợp lệ theo ma trận vòng đời.'',1;
            DECLARE @before decimal(19,6)=(SELECT SUM(PackedQty) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId);
            DECLARE @after decimal(19,6)=CASE WHEN @ToState IN(''RETIRED'',''CONSUMED'',''SHIPPED'',''VOID'') THEN 0 ELSE @before END;
            EXEC sys.sp_set_session_context @key=N''FVN_HU_TRANSITION'',@value=1;
            IF @from IS NULL
                INSERT MES.FVN_HandlingUnitLifecycle(HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
                VALUES(@HandlingUnitId,@ToState,SYSUTCDATETIME(),@ActorCode);
            ELSE
                UPDATE MES.FVN_HandlingUnitLifecycle SET LifecycleState=@ToState,StateChangedAtUtc=SYSUTCDATETIME(),StateChangedBy=@ActorCode
                WHERE HandlingUnitId=@HandlingUnitId;
            EXEC sys.sp_set_session_context @key=N''FVN_HU_TRANSITION'',@value=0;
            INSERT MES.FVN_HandlingUnitLifecycleEvent(HandlingUnitId,EventType,FromState,ToState,QuantityBefore,QuantityAfter,
                OperationId,OperationLineId,SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
            VALUES(@HandlingUnitId,@EventType,@from,@ToState,@before,@after,@OperationId,@OperationLineId,@SourceDocumentType,@SourceDocumentId,@IdempotencyKey,@ActorCode);
        END;
        IF @own=1 COMMIT;
        SELECT HandlingUnitId,LifecycleState,StateChangedAtUtc FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N''FVN_HU_TRANSITION'',@value=0;
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;');
    EXEC(N'ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 59890,N''Helper phải chạy trong transaction nhận linh kiện.'',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@Actor)),N'''') IS NULL
        THROW 59891,N''ComponentLot, số lượng dương và Actor là bắt buộc.'',1;
    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),@Lock int;
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@Qr=c.QrPayload,
           @MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo
    FROM MES.FVN_ComponentLot c
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 59892,N''Không tìm thấy component tem.'',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL THROW 59893,N''Component tem chưa liên kết MaterialLot.'',1;
    IF LEN(@Qr)>120 THROW 59894,N''QR tem vượt giới hạn QR của HU.'',1;
    DECLARE @Resource nvarchar(255)=N''FVN_TemHandlingUnit:''+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
    IF @Lock<0 THROW 59895,N''Không khóa được component tem.'',1;
    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;
    IF @HuId IS NULL
    BEGIN
        DECLARE @Code nvarchar(80)=LEFT(N''TEM-''+@LotNo+N''-''+CONVERT(nvarchar(10),@TemNo),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@Code,@Qr,''BOX'',''SEALED'',@Actor,@Actor,SYSUTCDATETIME());
        SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
    END
    ELSE
    BEGIN
        IF @HuSite<>@Site OR @HuStatus<>''SEALED''
            THROW 59896,N''HU tem hiện hữu không thuộc Site hoặc không ở trạng thái SEALED.'',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=PackedQty+@Quantity,AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
        IF @@ROWCOUNT<>1 THROW 59897,N''HU tem hiện hữu chứa PartNo/LOT khác với component tem.'',1;
    END;
END;');
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create;

    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitPhase1Readiness;
    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation;

    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK';
    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='NONE' AND ToState='LEGACY_UNCLASSIFIED' AND EventType='STATUS_CORRECTED';

    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptLine_ReceivedLabelPrint')
        ALTER TABLE MES.FVN_ComponentReceiptLine DROP CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedLabelPrint;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentReceiptLine_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptLine DROP CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedHU;
    IF EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'UX_FVN_ComponentReceiptLine_ReceivedHU')
        DROP INDEX UX_FVN_ComponentReceiptLine_ReceivedHU ON MES.FVN_ComponentReceiptLine;
    IF OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation;
    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NOT NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine DROP COLUMN ReceivedLabelPrintId;
    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NOT NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine DROP COLUMN ReceivedHandlingUnitId;

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperationLine DROP COLUMN AddedBy;

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledBy;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledAtUtc') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledAtUtc;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelReason') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelReason;

    DROP TABLE MES.FVN_HandlingUnitPhase1Control;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='300';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO
