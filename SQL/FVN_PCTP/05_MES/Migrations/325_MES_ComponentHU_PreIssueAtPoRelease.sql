/*
 Migration 325: create the supplier-facing HU identity at PO release, before the goods leave the supplier.
 The supplier label QR is the existing ComponentLot.QrPayload (FVN1|LOT|TEM). This migration does not introduce another QR format. Existing migration 321 may create a separate internal HU QR only when a carton is partially received and its received quantity is split into a new HU.

 Release-time contract:
 - ComponentLot rows already represent cartons (PackSpec + final partial carton are calculated by migration 221).
 - Each active, not-yet-received ComponentLot gets one OPEN HU with the same QR, one content row
   containing its full remaining quantity, and lifecycle AWAITING_RECEIPT.
 - Receipt migrations 303/321 then consume that exact source HU. A partial receipt leaves the
   source HU OPEN with its remaining quantity; the final receipt seals and moves it IN_STOCK.
 - Printing remains the existing 16-up A4 ComponentPoLabelSheet; this migration only restores
   pre-receipt identity validation. It does not post stock or mark an HU received.

 SQL Server 2016 compatible. Forward-only, idempotent backfill + trigger.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62500,N'Migration 325 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='221')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='224')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='320')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='321')
    THROW 62501,N'Cần migrations 221, 224, 293, 294, 303, 320 và 321 trước migration 325.',1;
IF OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentPurchaseOrderLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentPurchaseOrder',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P') IS NULL
    THROW 62502,N'Thiếu đối tượng nền PO / LOT / HU / lifecycle.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='325')
    THROW 62503,N'Migration 325 đã được ghi nhận; không chạy lại.',1;
GO

/*
 The helper is called by an AFTER INSERT/UPDATE trigger. It runs in the caller's
 transaction, so a failed HU allocation rolls back the PO release/re-issue too.
*/
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_EnsurePreIssueHU',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_EnsurePreIssueHU AS RETURN 0;');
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

IF OBJECT_ID(N'MES.tr_FVN_ComponentLot_PreIssueHU',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentLot_PreIssueHU;
GO
CREATE TRIGGER MES.tr_FVN_ComponentLot_PreIssueHU
ON MES.FVN_ComponentLot
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM deleted) AND NOT UPDATE(MaterialLotId)
        RETURN;
    DECLARE @Id bigint,@Actor nvarchar(128);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ComponentLotId,
               COALESCE(NULLIF(LTRIM(RTRIM(po.ReleasedBy)),N''),NULLIF(LTRIM(RTRIM(po.UpdatedBy)),N''),N'MES-PO-RELEASE')
        FROM inserted i
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=i.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        WHERE po.Status IN('VALIDATED','RELEASED','PARTIALLY_RECEIVED','RECEIVED')
          AND i.Status IN('ISSUED','PARTIALLY_RECEIVED')
          AND i.IssuedQty>i.ReceivedQty
          AND i.MaterialLotId IS NOT NULL;
    OPEN c;
    FETCH NEXT FROM c INTO @Id,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_ComponentLot_EnsurePreIssueHU @ComponentLotId=@Id,@ActorCode=@Actor;
        FETCH NEXT FROM c INTO @Id,@Actor;
    END;
    CLOSE c;
    DEALLOCATE c;
END;
GO

/* Restore controlled PO label printing for the HU already allocated above.
   Unlike migration 295, this procedure never creates a missing HU at print time. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_EnsureLabelIdentity
    @QrPayload nvarchar(120),
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @QrPayload IS NULL OR @ActorCode IS NULL
        THROW 62530,N'QR và người thao tác là bắt buộc.',1;

    DECLARE @HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),
            @LotId bigint,@LotSite nvarchar(30),@LotStatus varchar(20),
            @Issued decimal(18,3),@Received decimal(18,3),@Packed decimal(19,6),
            @Lifecycle varchar(24);
    SELECT @LotId=c.ComponentLotId,@LotSite=c.SiteCode,@LotStatus=c.Status,
           @Issued=c.IssuedQty,@Received=c.ReceivedQty
    FROM MES.FVN_ComponentLot c WHERE c.QrPayload=@QrPayload;

    IF @LotId IS NOT NULL AND @LotStatus='CANCELLED'
        THROW 62531,N'Tem LOT đã hủy; không được in hoặc in lại.',1;

    SELECT @HuId=h.HandlingUnitId,@HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus
    FROM MES.FVN_HandlingUnit h WHERE h.QrPayload=@QrPayload;
    IF @HuId IS NULL
        THROW 62532,N'QR chưa có HU được cấp tại thời điểm phát hành PO. Không tự tạo HU khi in tem.',1;
    IF @LotId IS NOT NULL AND @HuSite<>@LotSite
        THROW 62533,N'QR HU thuộc Site khác với ComponentLot.',1;

    IF @LotId IS NOT NULL
    BEGIN
        SELECT @Lifecycle=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HuId;
        SELECT @Packed=SUM(PackedQty) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId;

        IF @Lifecycle='AWAITING_RECEIPT'
        BEGIN
            IF @HuStatus<>'OPEN' OR @Packed IS NULL OR @Packed<>@Issued-@Received
                THROW 62534,N'HU chờ nhận phải OPEN và số lượng phải bằng phần ComponentLot còn chưa nhận.',1;
        END
        ELSE IF @Lifecycle IS NULL OR @Lifecycle NOT IN('IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD')
            THROW 62535,N'Lifecycle HU không hợp lệ để in tem.',1;
    END;

    SELECT @HuId AS HandlingUnitId,@HuSite AS SiteCode,@QrPayload AS QrPayload;
END;
GO

/* Safe backfill: only still-unreceived released PO cartons; no stock is posted. */
DECLARE @Id bigint,@Actor nvarchar(128);
DECLARE backfill CURSOR LOCAL FAST_FORWARD FOR
    SELECT c.ComponentLotId,
           COALESCE(NULLIF(LTRIM(RTRIM(po.ReleasedBy)),N''),NULLIF(LTRIM(RTRIM(po.UpdatedBy)),N''),N'MIGRATION-325')
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
    WHERE po.Status IN('RELEASED','PARTIALLY_RECEIVED','RECEIVED')
      AND c.Status IN('ISSUED','PARTIALLY_RECEIVED')
      AND c.IssuedQty>c.ReceivedQty
      AND c.MaterialLotId IS NOT NULL;
OPEN backfill;
FETCH NEXT FROM backfill INTO @Id,@Actor;
WHILE @@FETCH_STATUS=0
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC MES.usp_FVN_ComponentLot_EnsurePreIssueHU @ComponentLotId=@Id,@ActorCode=@Actor;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        CLOSE backfill;
        DEALLOCATE backfill;
        THROW;
    END CATCH;
    FETCH NEXT FROM backfill INTO @Id,@Actor;
END;
CLOSE backfill;
DEALLOCATE backfill;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('325',N'Pre-issue component HU QR at PO release for supplier A4 label printing');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='325';
GO
