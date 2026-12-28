/* 383 - Gỡ các module chặn migration 380 + tem linh kiện nhận hàng theo HU/LabelId (audit §6.2, các mục 1-4; migration 381).
   Mỗi module được viết lại từ ĐỊNH NGHĨA CUỐI trong migrations (module không bị vá sau đó), sửa từng đoạn bằng thay thế khớp đúng một lần
   khi dựng file; riêng ListIssueCandidates (bị vá 237/241) cắt trực tiếp trên định nghĩa thật và DỪNG nếu mốc lệch (không ghi gì).
   1. Cắt tham chiếu bảng *LotCombine*: vw_FVN_HandlingUnitOperationHistory, vw_FVN_FgCartonBalance, usp_FVN_ComponentHU_ListIssueCandidates.
      Cột kết quả giữ nguyên tên/kiểu (HeldByOpenCombineQty/PartFreeQty/OpenCombineNo/LotHeldQty còn, giá trị 0/NULL).
   2. Nhận hàng theo HU/LabelId: usp_FVN_ComponentPO_Release (chỉ kiểm tra + RELEASED, KHÔNG tạo ComponentLot), usp_FVN_ComponentReceipt_Post
      (QR 850 + 4 tham số tem cho nhận một phần), usp_FVN_ComponentLot_ReceiveHandlingUnit (thay SyncTemHandlingUnit; không cấp lot|tem, không
      dùng ComponentTagReissue: nhận một phần = hủy HU nguồn, tạo HU phần đã nhận IN_STOCK + HU phần còn lại AWAITING_RECEIPT, mỗi HU một LabelId/QR v3
      do C# dựng; ghi vết ở FVN_ComponentReceiptHandlingUnitAllocation.RemainderHandlingUnitId). Xóa usp_FVN_ComponentPoLine_ReissueRemaining
      (in thêm = PlanLabels + IssueLabels của 381).
      Bỏ tham chiếu FVN_ComponentLabelClaim / FVN_ComponentLotLabelHistory / FVN_ComponentTagReissue trong Void, PO_Transition, ShortClose, HuLifecycle
      (các bảng này xóa ở migration sau). Siết kiểm QR trong IssueLabels (381) bằng ufn_FVN_QrV3SingleLotMatches (JSON thiếu khóa => từ chối).
   3. Xóa dbo.usp_FVN_377_WidenQr (công cụ một lần của 377).
   4. HandlingUnit_ResolveQr nhận QR 850; thêm usp_FVN_Label_Resolve theo LabelId (audit §10).
   Định nghĩa trước khi sửa lưu ở MES.FVN_Purge379Backup (nếu có). CHƯA chạy thử trên SQL Server. Chạy lại được. Sau 383 chạy lại 380.
   Chưa làm ở 383 (cần định nghĩa thật trên DB): Delivery_ScanAndAllocate, Delivery_ScanMultiLotHandlingUnit, ProductionOutput_PackageBuild. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66850,N'Migration 383 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('374','376','378','381','382'))<>5
    THROW 66851,N'Cần migrations 374, 376, 378, 381 và 382 trước 383.',1;
IF (SELECT compatibility_level FROM sys.databases WHERE name=DB_NAME())<130 THROW 66852,N'Cần compatibility level >= 130.',1;
GO
/* ---------- Sao lưu định nghĩa trước khi sửa ---------- */
IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NOT NULL
BEGIN
    DECLARE @B TABLE(Name nvarchar(300),Kind nvarchar(10));
    INSERT @B VALUES(N'MES.usp_FVN_ComponentPO_Release',N'proc'),(N'MES.usp_FVN_ComponentReceipt_Post',N'proc'),(N'MES.usp_FVN_ComponentPoLine_ReissueRemaining',N'proc'),
        (N'MES.usp_FVN_ComponentLot_Void',N'proc'),(N'MES.usp_FVN_ComponentPO_Transition',N'proc'),(N'MES.usp_FVN_ComponentPoLine_ShortClose',N'proc'),
        (N'MES.usp_FVN_ComponentPO_HuLifecycle',N'proc'),(N'MES.usp_FVN_ComponentPO_IssueLabels',N'proc'),(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'proc'),
        (N'MES.usp_FVN_ComponentHU_ListIssueCandidates',N'proc'),(N'dbo.usp_FVN_377_WidenQr',N'proc'),
        (N'MES.vw_FVN_HandlingUnitOperationHistory',N'view'),(N'MES.vw_FVN_FgCartonBalance',N'view');
    INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
    SELECT b.Name,b.Kind,OBJECT_DEFINITION(OBJECT_ID(b.Name)) FROM @B b WHERE OBJECT_ID(b.Name) IS NOT NULL;
END;
GO
/* ---------- 1. Cột/độ rộng ---------- */
IF COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainderHandlingUnitId') IS NULL
    ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD RemainderHandlingUnitId bigint NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_CRHUAlloc_RemainderHu')
    ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation WITH CHECK ADD CONSTRAINT FK_FVN_CRHUAlloc_RemainderHu
        FOREIGN KEY(RemainderHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
GO
DECLARE @len int,@nul bit,@sql nvarchar(400);
SELECT @len=max_length,@nul=is_nullable FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'QrPayload';
IF @len IS NOT NULL AND @len<>-1 AND @len<1700
BEGIN
    SET @sql=N'ALTER TABLE MES.FVN_ComponentReceiptLine ALTER COLUMN QrPayload nvarchar(850) '+CASE WHEN @nul=1 THEN N'NULL' ELSE N'NOT NULL' END+N';';
    EXEC(@sql);
END;
GO
/* ---------- 2a. Kiểm QR một LOT ---------- */
IF OBJECT_ID(N'MES.ufn_FVN_QrV3SingleLotMatches',N'FN') IS NULL EXEC(N'CREATE FUNCTION MES.ufn_FVN_QrV3SingleLotMatches() RETURNS int AS BEGIN RETURN 0; END;');
GO
ALTER FUNCTION MES.ufn_FVN_QrV3SingleLotMatches
(@Qr nvarchar(850),@LabelId varchar(36),@Category varchar(10),@Type varchar(8),@Site nvarchar(30),@Part nvarchar(100),
 @Lot nvarchar(120),@Qty decimal(19,6),@Uom nvarchar(20))
RETURNS bit
AS
BEGIN
    /* 1 khi QR là FVN v3 mang đúng LabelId, đúng loại tem/Site/PartNo và có ĐÚNG MỘT dòng nội dung khớp LOT/số lượng/đơn vị. Thiếu khóa JSON = 0. */
    IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,@LabelId)=0 RETURN 0;
    DECLARE @J varchar(max)=MES.ufn_FVN_QrV3Json(@Qr);
    IF @J IS NULL RETURN 0;
    IF ISNULL(JSON_VALUE(@J,'$.labelCategory'),'')<>@Category OR ISNULL(JSON_VALUE(@J,'$.labelType'),'')<>@Type RETURN 0;
    IF ISNULL(JSON_VALUE(@J,'$.site'),'') COLLATE Latin1_General_BIN2<>@Site COLLATE Latin1_General_BIN2 RETURN 0;
    IF ISNULL(JSON_VALUE(@J,'$.partNo'),'') COLLATE Latin1_General_BIN2<>@Part COLLATE Latin1_General_BIN2 RETURN 0;
    IF (SELECT COUNT(*) FROM OPENJSON(@J,'$.contents'))<>1 RETURN 0;
    IF NOT EXISTS(SELECT 1 FROM OPENJSON(@J,'$.contents') WITH(lotNo nvarchar(120) '$.lotNo',quantity decimal(19,6) '$.quantity',uom nvarchar(20) '$.uom') x
                  WHERE x.lotNo COLLATE Latin1_General_BIN2=@Lot COLLATE Latin1_General_BIN2 AND x.quantity=@Qty
                    AND x.uom COLLATE Latin1_General_BIN2=@Uom COLLATE Latin1_General_BIN2) RETURN 0;
    RETURN 1;
END;
GO
/* ---------- 2b. Siết IssueLabels (381) ---------- */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_IssueLabels
    @PurchaseOrderId bigint, @ActorCode nvarchar(128), @LotIssueDate date, @Labels MES.tt_FVN_LabelQr READONLY
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL OR @LotIssueDate IS NULL
        THROW 66530,N'PurchaseOrderId, ActorCode và LotIssueDate là bắt buộc (dùng đúng ngày của kế hoạch tem).',1;
    DECLARE @Actor nvarchar(128)=LEFT(LTRIM(RTRIM(@ActorCode)),128);
    DECLARE @Status varchar(20),@Supplier nvarchar(60),@Site nvarchar(30);
    CREATE TABLE #Plan(PurchaseOrderLineId bigint NOT NULL,Seq int NOT NULL,TemOrdinal int NOT NULL,LotNo nvarchar(120) NOT NULL,Qty decimal(18,3) NOT NULL);
    CREATE TABLE #Made(ComponentLotId bigint,HandlingUnitId bigint,LabelId varchar(36),LotNo nvarchar(120),TemNo int,Qty decimal(18,3),QrPayload nvarchar(850));
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status=Status,@Supplier=SupplierCode,@Site=SiteCode FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK) WHERE PurchaseOrderId=@PurchaseOrderId;
        IF @Status IS NULL THROW 66531,N'Không tìm thấy PO.',1;
        IF @Status NOT IN('RELEASED','PARTIALLY_RECEIVED') THROW 66532,N'Chỉ PO đã phát hành mới phát hành tem.',1;

        DECLARE @Sup5 char(5),@Line bigint;
        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode=@Supplier,@SupplierId5=@Sup5 OUTPUT;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT PurchaseOrderLineId FROM MES.FVN_ComponentPurchaseOrderLine WITH(UPDLOCK,HOLDLOCK) WHERE PurchaseOrderId=@PurchaseOrderId ORDER BY [LineNo];
        OPEN c; FETCH NEXT FROM c INTO @Line;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_ComponentPoLine_LabelPlanCore @PurchaseOrderLineId=@Line,@SupplierId5=@Sup5,@LotIssueDate=@LotIssueDate;
            FETCH NEXT FROM c INTO @Line;
        END;
        CLOSE c; DEALLOCATE c;
        IF NOT EXISTS(SELECT 1 FROM #Plan) BEGIN COMMIT TRANSACTION; SELECT TOP(0) * FROM #Made; RETURN; END;

        /* Mỗi tem trong kế hoạch phải có đúng một QR; không nhận QR ngoài kế hoạch. */
        DECLARE @Need int=(SELECT COUNT(*) FROM #Plan),@Got int=(SELECT COUNT(*) FROM @Labels);
        IF @Need<>@Got THROW 66533,N'Số QR gửi lên khác số tem trong kế hoạch (kế hoạch có thể đã đổi: lấy lại PlanLabels).',1;

        DECLARE @L bigint,@S int,@O int,@Lot nvarchar(120),@Qty decimal(18,3),@Key nvarchar(180),@Id varchar(36),@Qr nvarchar(850),
                @Part nvarchar(100),@Uom nvarchar(20),@Json varchar(max),@CLotId bigint,@MatId bigint,@HuId bigint,@LotType varchar(12),
                @Code nvarchar(80),@PreKey nvarchar(180);
        DECLARE d CURSOR LOCAL FAST_FORWARD FOR SELECT PurchaseOrderLineId,Seq,TemOrdinal,LotNo,Qty FROM #Plan ORDER BY PurchaseOrderLineId,Seq;
        OPEN d; FETCH NEXT FROM d INTO @L,@S,@O,@Lot,@Qty;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @Key=N'COMPPO-LINE:'+CONVERT(nvarchar(20),@L)+N':'+CONVERT(nvarchar(10),@O);
            SELECT @Id=LabelId FROM MES.FVN_LabelIdentity WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory='COMPONENT' AND LabelType='CARTON';
            IF @Id IS NULL THROW 66534,N'Chưa cấp LabelId cho tem trong kế hoạch: gọi usp_FVN_ComponentPO_PlanLabels trước.',1;
            SELECT @Qr=QrPayload FROM @Labels WHERE LabelId=@Id;
            IF @Qr IS NULL THROW 66535,N'Thiếu QR cho một tem trong kế hoạch.',1;
            IF MES.ufn_FVN_QrV3Check(@Qr,@Id)=0 THROW 66536,N'QR không phải FVN v3 mang đúng LabelId.',1;
            IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId=@Id) THROW 66537,N'LabelId đã gắn HU: mỗi lần phát hành tem chỉ có một HU.',1;

            SELECT @Part=l.PartNo,@Uom=ISNULL(NULLIF(LTRIM(RTRIM(l.UnitCode)),N''),N'PCS') FROM MES.FVN_ComponentPurchaseOrderLine l WHERE l.PurchaseOrderLineId=@L;
            IF MES.ufn_FVN_QrV3SingleLotMatches(@Qr,@Id,'COMPONENT','CARTON',@Site,@Part,@Lot,@Qty,@Uom)=0
                THROW 66538,N'Nội dung QR không khớp kế hoạch tem (Site/PartNo/LOT/số lượng/đơn vị/loại tem).',1;

            /* MaterialLot RAW (một LOT cho nhiều tem), khóa theo LOT như cũ. */
            DECLARE @Lock int,@Res nvarchar(255)=N'FVN_ComponentLot:'+@Site+N':'+@Lot;
            EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
            IF @Lock<0 THROW 66539,N'Không khóa được LOT linh kiện.',1;
            SET @MatId=NULL; SET @LotType=NULL;
            SELECT @MatId=MaterialLotId,@LotType=LotType FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@Site AND PartNo=@Part AND LotNo=@Lot;
            IF @MatId IS NOT NULL AND @LotType<>'RAW' THROW 66540,N'LotNo đã tồn tại như lot không phải RAW.',1;
            IF @MatId IS NULL
            BEGIN
                INSERT MES.FVN_MaterialLot(SiteCode,PartNo,LotNo,LotType,SupplierLotNo,SupplierCode,LotStatus,SourceSystem,SourceReference)
                VALUES(@Site,@Part,@Lot,'RAW',@Lot,@Supplier,'BLOCKED','MES',N'COMPONENT_PO_LINE:'+CONVERT(nvarchar(30),@L));
                SET @MatId=SCOPE_IDENTITY();
            END;

            DECLARE @Tem int=@O;  /* số thứ tự tem trong dòng PO; chỉ để hiển thị, không là danh tính */
            SELECT @Tem=ISNULL(MAX(TemNo),0)+1 FROM MES.FVN_ComponentLot WHERE SiteCode=@Site AND LotNo=@Lot;
            INSERT MES.FVN_ComponentLot(PurchaseOrderLineId,SiteCode,PartNo,SupplierCode,LotNo,TemNo,LotIssueDate,IssuedQty,QrPayload,MaterialLotId,LabelId)
            VALUES(@L,@Site,@Part,@Supplier,@Lot,@Tem,@LotIssueDate,@Qty,@Qr,@MatId,@Id);
            SET @CLotId=SCOPE_IDENTITY();

            SET @Code=CASE WHEN LEN(CONCAT(N'TEM-',@Lot,N'-',CONVERT(nvarchar(10),@Tem)))<=80 THEN CONCAT(N'TEM-',@Lot,N'-',CONVERT(nvarchar(10),@Tem))
                           ELSE CONCAT(N'TEM-',LEFT(@Lot,55),N'-',CONVERT(nvarchar(20),@CLotId)) END;
            INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy)
            VALUES(NEWID(),@Site,@Code,@Qr,@Id,'BOX','OPEN',@Actor);
            SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());
            UPDATE MES.FVN_ComponentLot SET HandlingUnitId=@HuId WHERE ComponentLotId=@CLotId;

            INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
            VALUES(@HuId,@MatId,@Part,@Lot,NULL,@Qty,@Actor);

            /* Vòng đời: trigger 300 gán CREATED khi tạo HU; chuyển sang AWAITING_RECEIPT theo ma trận (giống 338). */
            SET @PreKey=CONCAT(N'M338-PREISSUE-',CONVERT(nvarchar(20),@HuId));
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HuId)
                INSERT MES.FVN_HandlingUnitLifecycle(HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy) VALUES(@HuId,'CREATED',SYSUTCDATETIME(),@Actor);
            EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@HuId,@ToState='AWAITING_RECEIPT',@EventType='PRODUCTION_RELEASED',
                 @IdempotencyKey=@PreKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
                 @SourceDocumentType=N'COMPONENT_PO_LOT',@SourceDocumentId=@CLotId,@ReturnResult=0;
            INSERT MES.FVN_HandlingUnitLifecycleEvent(HandlingUnitId,EventType,FromState,ToState,QuantityBefore,QuantityAfter,SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
            VALUES(@HuId,'HU_CREATED',NULL,'AWAITING_RECEIPT',0,@Qty,N'COMPONENT_PO_LOT',@CLotId,N'M325-COMP-HU-'+CONVERT(nvarchar(30),@CLotId),@Actor);

            INSERT #Made VALUES(@CLotId,@HuId,@Id,@Lot,@Tem,@Qty,@Qr);
            FETCH NEXT FROM d INTO @L,@S,@O,@Lot,@Qty;
        END;
        CLOSE d; DEALLOCATE d;
        COMMIT TRANSACTION;
        SELECT ComponentLotId,HandlingUnitId,LabelId,LotNo,TemNo,Qty,QrPayload FROM #Made ORDER BY ComponentLotId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','c')>=0 CLOSE c; IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF CURSOR_STATUS('local','d')>=0 CLOSE d; IF CURSOR_STATUS('local','d')>-3 DEALLOCATE d;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
/* ---------- 2c. Release: chỉ kiểm tra + RELEASED ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_Release',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_Release AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_Release
    @PurchaseOrderId bigint, @ReleasedBy nvarchar(100), @LotIssueDate date = NULL   /* @LotIssueDate giữ cho tương thích; ngày LOT nay do PlanLabels quyết định */
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 53210, 'PurchaseOrderId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ReleasedBy)), N'') IS NULL THROW 53211, 'ReleasedBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(20), @SupplierCode nvarchar(60), @SiteCode nvarchar(30);
        SELECT @Status = Status, @SupplierCode = SupplierCode, @SiteCode = SiteCode
          FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @PurchaseOrderId;
        IF @Status IS NULL THROW 53212, 'Component purchase order was not found.', 1;
        IF @Status IN ('CANCELLED', 'CLOSED') THROW 53213, 'Closed/cancelled order cannot be released.', 1;
        IF @Status IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED')
        BEGIN
            COMMIT TRANSACTION;
            SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
              FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
             WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
            RETURN;
        END;
        IF @Status <> 'VALIDATED' THROW 53214, 'Only a VALIDATED MES order can be released.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId AND (SiteCode <> @SiteCode OR OrderQty <= 0))
            THROW 53215, 'Order line SiteCode or quantity is invalid.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId)
            THROW 53216, 'Order has no lines.', 1;
        /* Mọi mã hàng phải có quy cách đóng gói đang hiệu lực (riêng NCC hoặc chung) để PlanLabels chia tem. */
        DECLARE @Missing nvarchar(2000), @MissingMsg nvarchar(2047);
        SET @Missing = (SELECT N', ' + x.PartNo
                          FROM (SELECT DISTINCT l.PartNo FROM MES.FVN_ComponentPurchaseOrderLine l
                                 WHERE l.PurchaseOrderId = @PurchaseOrderId
                                   AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPackSpec s
                                                    WHERE s.SiteCode = l.SiteCode AND s.PartNo = l.PartNo AND s.IsActive = 1
                                                      AND s.SupplierCode IN (@SupplierCode, N''))) x
                         ORDER BY x.PartNo FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(2000)');
        IF @Missing IS NOT NULL
        BEGIN
            SET @MissingMsg = N'Chưa có quy cách đóng gói cho mã: ' + STUFF(@Missing, 1, 2, N'') + N'. Khai báo quy cách rồi phát hành lại.';
            THROW 54360, @MissingMsg, 1;
        END;
        UPDATE MES.FVN_ComponentPurchaseOrder
           SET Status = 'RELEASED', ReleasedAtUtc = SYSUTCDATETIME(), ReleasedBy = @ReleasedBy,
               UpdatedAtUtc = SYSUTCDATETIME(), UpdatedBy = @ReleasedBy
         WHERE PurchaseOrderId = @PurchaseOrderId;
        COMMIT TRANSACTION;
        SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
          FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
         WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
/* ---------- 2d. Nhận hàng theo HU/LabelId ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_ReceiveHandlingUnit AS RETURN 0;');
GO
/* 383: chỉ ALTER khi proc CHƯA mang bản vá 414/423 (kiểm theo định nghĩa hiện tại, trong chính batch này). */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P') IS NOT NULL AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')) IS NULL
    THROW 67160,N'Không đọc được định nghĩa proc nhận hàng; dừng để tránh ghi đè.',1;
IF CHARINDEX(N'RemainderTemNo',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N''))=0
   AND CHARINDEX(N'423_BEGIN',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N''))=0
    EXEC sys.sp_executesql N'ALTER PROCEDURE MES.usp_FVN_ComponentLot_ReceiveHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(128),@ReceiptLineId bigint,@IdempotencyKey nvarchar(180),
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL,
    @ReceivedLabelId varchar(36)=NULL,@ReceivedQr nvarchar(850)=NULL,@RemainderLabelId varchar(36)=NULL,@RemainderQr nvarchar(850)=NULL
AS
BEGIN
    /* Thay usp_FVN_ComponentLot_SyncTemHandlingUnit. Tem trước nhận hàng = HU AWAITING_RECEIPT có LabelId (381).
       Nhận ĐỦ/CUỐI: HU nguồn -> IN_STOCK. Nhận MỘT PHẦN: HU nguồn bị hủy; HU phần đã nhận (IN_STOCK) và HU phần còn lại (AWAITING_RECEIPT)
       mỗi HU một LabelId + QR v3 do C# dựng với khóa COMPREC:<IdempotencyKey>:RECEIVED / :REMAINDER. */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60053,N''Helper phải chạy trong transaction nhận linh kiện.'',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ReceiptLineId IS NULL OR NULLIF(LTRIM(RTRIM(@Actor)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL
        THROW 60054,N''ComponentLot, số lượng, ReceiptLineId, IdempotencyKey và Actor là bắt buộc.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE ComponentReceiptLineId=@ReceiptLineId AND ReceivedHandlingUnitId IS NOT NULL)
        THROW 60069,N''Dòng receipt đã được phân bổ HU; không được chạy helper lần hai.'',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,@MaterialLotId bigint,@InternalLot nvarchar(120),
            @IssuedQty decimal(19,6),@TotalReceivedQty decimal(19,6),@RemainingBefore decimal(19,6),@RemainingAfter decimal(19,6),
            @SourceHuId bigint,@SourceSite nvarchar(30),@SourceStatus varchar(16),@SourceQty decimal(19,6),@SourceLife varchar(24),
            @ReceivedHuId bigint,@RemainderHuId bigint,@NewUid uniqueidentifier,@NewCode nvarchar(80),@Uom nvarchar(20),@Qr nvarchar(850),
            @PrintId bigint,@PrintKey nvarchar(180),@SplitMode varchar(12),@Lock int,@TransitionKey nvarchar(180),@Res nvarchar(255),
            @ExpKey nvarchar(180);

    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @IssuedQty=c.IssuedQty,@TotalReceivedQty=c.ReceivedQty,@SourceHuId=c.HandlingUnitId,@Qr=c.QrPayload,
           @Uom=ISNULL(NULLIF(LTRIM(RTRIM(pl.UnitCode)),N''''),N''PCS'')
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    LEFT JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=c.PurchaseOrderLineId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 60055,N''Không tìm thấy component tem.'',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL THROW 60056,N''Component tem chưa liên kết đầy đủ MaterialLot/PartNo.'',1;
    IF @SourceHuId IS NULL THROW 66600,N''Tem chưa có HU (không phát hành qua usp_FVN_ComponentPO_IssueLabels).'',1;
    IF @TotalReceivedQty<@Quantity OR @IssuedQty<@TotalReceivedQty THROW 60058,N''Số lượng receipt/component lot không hợp lệ.'',1;
    SET @RemainingBefore=@IssuedQty-(@TotalReceivedQty-@Quantity);
    SET @RemainingAfter=@IssuedQty-@TotalReceivedQty;
    IF @RemainingBefore<=0 OR @RemainingAfter<0 OR @Quantity>@RemainingBefore THROW 60059,N''Số lượng nhận vượt phần còn lại của component LOT.'',1;

    SET @Res=CONCAT(N''FVN_TemHandlingUnit:'',CONVERT(nvarchar(20),@SourceHuId));
    EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
    IF @Lock<0 THROW 60060,N''Không khóa được component tem.'',1;

    SELECT @SourceSite=SiteCode,@SourceStatus=HandlingUnitStatus FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@SourceHuId;
    IF @SourceSite<>@Site OR @SourceStatus<>''OPEN'' THROW 60061,N''HU nguồn đang nhận phải thuộc Site và ở trạng thái OPEN.'',1;
    SELECT @SourceQty=c.PackedQty FROM MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK)
    WHERE c.HandlingUnitId=@SourceHuId AND c.MaterialLotId=@MaterialLotId AND c.PartNo=@Part;
    IF @SourceQty IS NULL OR @SourceQty<>@RemainingBefore THROW 60062,N''Số lượng HU nguồn không khớp số lượng chưa nhận trước giao dịch.'',1;
    SELECT @SourceLife=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@SourceHuId;
    IF @SourceLife<>''AWAITING_RECEIPT'' THROW 60063,N''HU nguồn không ở AWAITING_RECEIPT; cần đối soát trước khi nhận tiếp.'',1;

    IF @RemainingAfter=0
    BEGIN
        /* NHẬN ĐỦ / CUỐI: dùng đúng tem đã in; phải có bản in PRINTED của HU này. */
        SELECT TOP(1) @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelSubjectType=''HU'' AND LabelSubjectId=@SourceHuId AND QrPayloadSnapshot=@Qr AND PrintStatus=''PRINTED''
        ORDER BY PrintedAtUtc DESC,LabelPrintId DESC;
        IF @PrintId IS NULL
            THROW 63131,N''Không tìm thấy bản in tem đã xác nhận PRINTED cho HU này. Không thể nhận bằng tem chưa phát hành.'',1;
        UPDATE MES.FVN_HandlingUnit SET HandlingUnitStatus=''SEALED'',SealedBy=@Actor,SealedAtUtc=SYSUTCDATETIME()
         WHERE HandlingUnitId=@SourceHuId AND HandlingUnitStatus=''OPEN'';
        IF @@ROWCOUNT<>1 THROW 60070,N''Không thể niêm phong HU nguồn khi nhận đủ.'',1;
        SET @TransitionKey=CONCAT(N''M383-CR-FULL-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@SourceHuId,@ToState=''IN_STOCK'',@EventType=''RECEIVED_INTO_STOCK'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        SET @ReceivedHuId=@SourceHuId;
        SET @SplitMode=CASE WHEN @RemainingBefore=@IssuedQty THEN ''FULL'' ELSE ''FINAL'' END;
    END
    ELSE
    BEGIN
        /* NHẬN MỘT PHẦN: cần 2 tem mới do C# dựng (phần đã nhận + phần còn lại). */
        IF NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'''') IS NULL
            THROW 60065,N''Nhận một phần cần LabelTemplateCode/Version để phát hành và in tem HU riêng.'',1;
        IF @ReceivedLabelId IS NULL OR @ReceivedQr IS NULL OR @RemainderLabelId IS NULL OR @RemainderQr IS NULL OR @ReceivedLabelId=@RemainderLabelId
            THROW 66601,N''Nhận một phần cần 2 LabelId + 2 QR v3 khác nhau (phần đã nhận và phần còn lại) do C# dựng.'',1;
        SET @ExpKey=CONCAT(N''COMPREC:'',@IdempotencyKey,N'':RECEIVED'');
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@ReceivedLabelId AND IdempotencyKey=@ExpKey AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'')
            THROW 66602,N''LabelId phần đã nhận phải cấp với khóa COMPREC:<IdempotencyKey>:RECEIVED, cùng Site, COMPONENT/CARTON.'',1;
        SET @ExpKey=CONCAT(N''COMPREC:'',@IdempotencyKey,N'':REMAINDER'');
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@RemainderLabelId AND IdempotencyKey=@ExpKey AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'')
            THROW 66603,N''LabelId phần còn lại phải cấp với khóa COMPREC:<IdempotencyKey>:REMAINDER, cùng Site, COMPONENT/CARTON.'',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId IN(@ReceivedLabelId,@RemainderLabelId))
            THROW 66604,N''LabelId đã gắn HU khác.'',1;
        IF MES.ufn_FVN_QrV3SingleLotMatches(@ReceivedQr,@ReceivedLabelId,''COMPONENT'',''CARTON'',@Site,@Part,@InternalLot,@Quantity,@Uom)=0
            THROW 66605,N''QR phần đã nhận không khớp (LabelId/Site/PartNo/LOT/số lượng nhận/đơn vị).'',1;
        IF MES.ufn_FVN_QrV3SingleLotMatches(@RemainderQr,@RemainderLabelId,''COMPONENT'',''CARTON'',@Site,@Part,@InternalLot,@RemainingAfter,@Uom)=0
            THROW 66606,N''QR phần còn lại không khớp (LabelId/Site/PartNo/LOT/số lượng còn lại/đơn vị).'',1;

        /* HU phần đã nhận: IN_STOCK, in tem mới. */
        SET @NewUid=NEWID(); SET @NewCode=CONCAT(N''HU-'',REPLACE(CONVERT(nvarchar(36),@NewUid),N''-'',N''''));
        INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@NewUid,@Site,@NewCode,@ReceivedQr,@ReceivedLabelId,''BOX'',''SEALED'',@Actor,@Actor,SYSUTCDATETIME());
        SET @ReceivedHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@ReceivedHuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
        SET @TransitionKey=CONCAT(N''M383-CR-OUTPUT-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@ReceivedHuId,@ToState=''IN_STOCK'',@EventType=''RECEIVED_INTO_STOCK'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        SET @PrintKey=CONCAT(N''M321-CR-PRINT-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest @QrPayload=@ReceivedQr,@PrintPurpose=''ORIGINAL'',@ReprintReason=NULL,
             @PreviousLabelDisposition=NULL,@ReplacesLabelPrintId=NULL,@LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
             @CopyCount=1,@RequestedBy=@Actor,@IdempotencyKey=@PrintKey;
        SELECT @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey=@PrintKey;
        IF @PrintId IS NULL THROW 60066,N''Không tạo được yêu cầu in tem cho HU nhận một phần.'',1;

        /* Tem gốc trên thùng còn trong kho bị hủy; phần còn lại nhận tem MỚI (HU mới, AWAITING_RECEIPT). */
        SET @TransitionKey=CONCAT(N''M383-REISSUE-VOID-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@SourceHuId,@ToState=''VOID'',@EventType=''VOIDED'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;

        SET @Res=CONCAT(N''FVN_ComponentLot:'',@Site,N'':'',@LotNo);
        EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
        IF @Lock<0 THROW 63801,N''Không khóa được LOT để đánh số tem mới.'',1;
        SET @NewUid=NEWID(); SET @NewCode=CONCAT(N''HU-'',REPLACE(CONVERT(nvarchar(36),@NewUid),N''-'',N''''));
        INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy)
        VALUES(@NewUid,@Site,@NewCode,@RemainderQr,@RemainderLabelId,''BOX'',''OPEN'',@Actor);
        SET @RemainderHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@RemainderHuId,@MaterialLotId,@Part,@InternalLot,NULL,@RemainingAfter,@Actor);
        SET @TransitionKey=CONCAT(N''M383-CR-REMAINDER-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@RemainderHuId,@ToState=''AWAITING_RECEIPT'',@EventType=''PRODUCTION_RELEASED'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        DECLARE @NewTemNo int;
        SELECT @NewTemNo=ISNULL(MAX(TemNo),0)+1 FROM MES.FVN_ComponentLot WHERE SiteCode=@Site AND LotNo=@LotNo;
        UPDATE MES.FVN_ComponentLot SET TemNo=@NewTemNo,QrPayload=@RemainderQr,LabelId=@RemainderLabelId,HandlingUnitId=@RemainderHuId
         WHERE ComponentLotId=@ComponentLotId;
        SET @SplitMode=''PARTIAL'';
    END;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,LabelPrintId,ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy,RemainderHandlingUnitId)
    VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@ReceivedHuId,@PrintId,@Quantity,@RemainingBefore,@RemainingAfter,@SplitMode,@Actor,@RemainderHuId);

    UPDATE MES.FVN_ComponentReceiptLine SET ReceivedHandlingUnitId=@ReceivedHuId,ReceivedLabelPrintId=@PrintId
     WHERE ComponentReceiptLineId=@ReceiptLineId AND InventoryTransactionId IS NOT NULL;
    IF @@ROWCOUNT<>1 THROW 60067,N''Không gắn được HU nhận thực tế vào dòng receipt.'',1;
END;';
ELSE
    PRINT N'383: giữ nguyên proc nhận hàng đã vá 414/423.';
GO
/* ---------- 2e. Receipt_Post v3 ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentReceipt_Post AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post
    @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(850),
    @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
    @IdempotencyKey nvarchar(180),@ReceivedAtUtc datetime2(3)=NULL,
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL,
    @ReceivedLabelId varchar(36)=NULL,@ReceivedQr nvarchar(850)=NULL,@RemainderLabelId varchar(36)=NULL,@RemainderQr nvarchar(850)=NULL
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
        EXEC MES.usp_FVN_ComponentLot_ReceiveHandlingUnit
            @ComponentLotId=@ComponentLotId,@Quantity=@Quantity,@Actor=@ReceivedBy,
            @ReceiptLineId=@ReceiptLineId,@IdempotencyKey=@IdempotencyKey,
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @ReceivedLabelId=@ReceivedLabelId,@ReceivedQr=@ReceivedQr,
            @RemainderLabelId=@RemainderLabelId,@RemainderQr=@RemainderQr;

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
/* ---------- 2f. Void / Transition / ShortClose: bỏ Claim/LabelHistory ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_Void',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_Void AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_Void
    @ComponentLotId bigint,
    @ActorCode      nvarchar(100),
    @Reason         nvarchar(300),
    @CorrelationId  uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ComponentLotId IS NULL OR @ComponentLotId <= 0 THROW 54380, 'ComponentLotId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54381, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54382, 'Recall reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LotNo nvarchar(120), @LotStatus varchar(20), @Recv decimal(18,3),
                @Qty decimal(18,3), @LineNo int, @LineId bigint, @Ev nvarchar(500), @StatusCode int;
        SELECT @LineId = c.PurchaseOrderLineId, @POId = l.PurchaseOrderId, @LineNo = l.[LineNo]
          FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
         WHERE c.ComponentLotId = @ComponentLotId;
        IF @POId IS NULL THROW 54383, 'Component LOT was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54384, 'Only a LOT of a RELEASED or PARTIALLY_RECEIVED order can be recalled.', 1;
        SELECT @LotNo = LotNo, @LotStatus = Status, @Recv = ReceivedQty, @Qty = IssuedQty
          FROM MES.FVN_ComponentLot WITH (UPDLOCK, HOLDLOCK) WHERE ComponentLotId = @ComponentLotId;
        IF @LotStatus <> 'ISSUED' OR @Recv <> 0
            THROW 54385, 'Only a LOT with nothing received can be recalled (a received LOT needs a return / receipt reversal).', 1;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED' WHERE ComponentLotId = @ComponentLotId;

        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' ', @LotNo, N' (', CONVERT(nvarchar(40), @Qty), N'): ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, @StatusCode, 'LOT_VOID', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @ComponentLotId AS ComponentLotId, @LotNo AS LotNo, @Qty AS VoidedQty, @POId AS PurchaseOrderId, @LineId AS PurchaseOrderLineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_Transition',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_Transition AS RETURN 0;');
GO

ALTER PROCEDURE MES.usp_FVN_ComponentPO_Transition
        @PurchaseOrderId bigint,
        @FromStatus int,
        @ToStatus int,
        @ActorCode nvarchar(100),
        @Reason nvarchar(500)=NULL,
        @CorrelationId uniqueidentifier=NULL
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 54330,'PurchaseOrderId is required.',1;
        IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 54331,'ActorCode is required.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.FVN_sys_WorkflowTransitions
            WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1)
            THROW 54332,'Transition is not configured in the shared workflow table.',1;
        IF @ToStatus IN(30,40)
            THROW 54333,'Receipt-driven statuses are posted by component receipt and cannot be set manually.',1;
        IF @ToStatus=900 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
            THROW 54334,'Cancel reason is required.',1;
        IF @ToStatus=50 AND @FromStatus=30 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
            THROW 54335,'Short-close reason is required.',1;

        DECLARE @Status varchar(20),@Action nvarchar(80),@Lots int=0,@Note nvarchar(500);
        SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
        BEGIN TRY
            BEGIN TRANSACTION;
            SELECT @Status=Status FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
            WHERE PurchaseOrderId=@PurchaseOrderId;
            IF @Status IS NULL THROW 54336,'Component purchase order was not found.',1;
            IF MES.fn_FVN_ComponentPoStatusCode(@Status)<>@FromStatus
                THROW 54337,'Order state has changed; reload and retry.',1;
            SELECT TOP (1) @Action=ActionName FROM dbo.FVN_sys_WorkflowTransitions
            WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1
            ORDER BY Id;

            IF @ToStatus=10
            BEGIN
                IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId=@PurchaseOrderId)
                    THROW 54338,'Cannot validate an order without lines.',1;
                IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine l
                          WHERE l.PurchaseOrderId=@PurchaseOrderId AND NOT EXISTS(
                            SELECT 1 FROM IFS.FVN_InventoryPart p WHERE p.SiteCode=l.SiteCode AND p.PartNo=l.PartNo))
                    THROW 54339,'A PartNo of the order no longer exists in the IFS part master.',1;
                IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder h
                          JOIN MES.FVN_SupplierIdentity s ON s.SupplierCode=h.SupplierCode
                          WHERE h.PurchaseOrderId=@PurchaseOrderId)
                    THROW 54340,'Supplier identity of the order does not exist.',1;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='VALIDATED',
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=20
            BEGIN
                /* Release chỉ kiểm tra và đặt RELEASED; tem (HU AWAITING_RECEIPT) phát hành bằng ComponentPO_PlanLabels/IssueLabels (381). */
                EXEC MES.usp_FVN_ComponentPO_Release @PurchaseOrderId=@PurchaseOrderId,@ReleasedBy=@ActorCode;
                SELECT @Lots=COUNT(*) FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=50
            BEGIN
                /* 220: the quantity still missing is recorded on every line as ShortClosedQty (it used to vanish silently). */
                DECLARE @CloseNote nvarchar(500)=ISNULL(@Reason,N'');
                UPDATE c SET Status='CANCELLED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0 AND c.Status='ISSUED';
                /* A part-received LOT is closed at the received quantity: IssuedQty is cut to ReceivedQty so DiffQty is 0. */
                UPDATE c SET OriginalIssuedQty=ISNULL(c.OriginalIssuedQty,c.IssuedQty),IssuedQty=c.ReceivedQty,Status='RECEIVED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.Status='PARTIALLY_RECEIVED';
                UPDATE MES.FVN_ComponentPurchaseOrderLine
                   SET ShortClosedQty=ShortClosedQty+(OrderQty-ReceivedQty-ShortClosedQty),
                       ShortCloseReason=LEFT(@CloseNote,500),ShortClosedBy=@ActorCode,ShortClosedAtUtc=SYSUTCDATETIME()
                WHERE PurchaseOrderId=@PurchaseOrderId AND OrderQty-ReceivedQty-ShortClosedQty>0;
                SET @Note=CASE WHEN @Reason IS NULL THEN NULL ELSE N'[CLOSE] '+@Reason END;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CLOSED',
                       Remarks=LEFT(CONCAT(Remarks+N' | ',@Note),500),
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE IF @ToStatus=900
            BEGIN
                IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine
                          WHERE PurchaseOrderId=@PurchaseOrderId AND ReceivedQty>0)
                    THROW 54341,'An order that already received quantity cannot be cancelled; use short close.',1;
                UPDATE c SET Status='CANCELLED'
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0;
                UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CANCELLED',
                       CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,
                       Remarks=LEFT(CONCAT(Remarks+N' | ',N'[CANCEL] '+@Reason),500),
                       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
                WHERE PurchaseOrderId=@PurchaseOrderId;
            END
            ELSE THROW 54342,'Unsupported component PO target status.',1;

            INSERT MES.FVN_ComponentPoWorkflowEvent(PurchaseOrderId,ProcessCode,FromStatus,ToStatus,ActionName,
                Reason,ActorCode,CorrelationId)
            VALUES(@PurchaseOrderId,'MES_COMPONENT_PO',@FromStatus,@ToStatus,@Action,@Reason,@ActorCode,@CorrelationId);
            COMMIT TRANSACTION;

            SELECT @PurchaseOrderId AS PurchaseOrderId,@FromStatus AS FromStatus,@ToStatus AS ToStatus,
                   'MES_COMPONENT_PO' AS ProcessCode,@Lots AS LotsIssued;
        END TRY
        BEGIN CATCH
            IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_ShortClose',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose
    @PurchaseOrderLineId bigint,
    @ActorCode           nvarchar(100),
    @Reason              nvarchar(500),
    @CorrelationId       uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId <= 0 THROW 54370, 'PurchaseOrderLineId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54371, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54372, 'Short-close reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LineNo int, @Outstanding decimal(18,3), @StatusCode int, @Ev nvarchar(500);
        SELECT @POId = PurchaseOrderId, @LineNo = [LineNo] FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @POId IS NULL THROW 54373, 'Component PO line was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54374, 'Only a RELEASED or PARTIALLY_RECEIVED order can short-close a line.', 1;
        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SELECT @Outstanding = OrderQty - ReceivedQty - ShortClosedQty
          FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @Outstanding <= 0 THROW 54375, 'This line has no outstanding quantity to short-close.', 1;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND ReceivedQty = 0 AND Status = 'ISSUED';
        UPDATE MES.FVN_ComponentLot SET OriginalIssuedQty = ISNULL(OriginalIssuedQty, IssuedQty), IssuedQty = ReceivedQty, Status = 'RECEIVED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'PARTIALLY_RECEIVED';

        UPDATE MES.FVN_ComponentPurchaseOrderLine
           SET ShortClosedQty = ShortClosedQty + @Outstanding, ShortCloseReason = @Reason,
               ShortClosedBy = @ActorCode, ShortClosedAtUtc = SYSUTCDATETIME()
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId = @POId, @ActorCode = @ActorCode;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @POId;
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' thieu ', CONVERT(nvarchar(40), @Outstanding), N': ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, MES.fn_FVN_ComponentPoStatusCode(@Status), 'LINE_SHORT_CLOSE', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @POId AS PurchaseOrderId, @PurchaseOrderLineId AS PurchaseOrderLineId, @LineNo AS [LineNo],
               @Outstanding AS ShortClosedNow, MES.fn_FVN_ComponentPoStatusCode(@Status) AS PoStatusCode;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_HuLifecycle',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_HuLifecycle AS RETURN 0;');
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
        RootQr nvarchar(850) NOT NULL
    );
    INSERT #Root(HandlingUnitId,ComponentLotId,RootQr)
    SELECT DISTINCT h.HandlingUnitId,c.ComponentLotId,h.QrPayload
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    OUTER APPLY(SELECT TOP(1) a.SourceHandlingUnitId FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                WHERE a.ComponentLotId=c.ComponentLotId ORDER BY a.AllocationId) first_src
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=COALESCE(first_src.SourceHandlingUnitId,c.HandlingUnitId) AND h.SiteCode=@SiteCode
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
    SELECT a.SourceHandlingUnitId,a.RemainderHandlingUnitId,'TAG_REISSUE',a.AllocationId,a.RemainingAfterQty
    FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=a.ComponentLotId
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    WHERE l.PurchaseOrderId=@PurchaseOrderId AND a.RemainderHandlingUnitId IS NOT NULL;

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
        RootQr nvarchar(850) NOT NULL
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
/* ---------- 3. View: bỏ nhánh *LotCombine* ---------- */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitOperationHistory',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitOperationHistory AS SELECT 1 AS c;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitOperationHistory
AS
SELECT CONVERT(varchar(30),'HU_OPERATION') AS Source,o.OperationId AS DocumentId,o.SiteCode,CONVERT(varchar(12),o.OperationType) AS OperationType,
       CONVERT(varchar(12),o.OperationStatus) AS Status,o.CreatedAtUtc,CONVERT(varchar(8),l.LineRole) AS LineRole,l.HandlingUnitId,l.MaterialLotId,l.Quantity
FROM MES.FVN_HandlingUnitOperation o JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=o.OperationId
UNION ALL
SELECT 'LEGACY_SPLIT_MERGE',m.SplitMergeId,m.SiteCode,m.OperationType,m.Status,m.CreatedAtUtc,
       CASE l.LineRole WHEN 'TARGET' THEN 'OUTPUT' ELSE l.LineRole END,l.HandlingUnitId,l.MaterialLotId,l.Quantity
FROM MES.FVN_HandlingUnitSplitMerge m JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeId=m.SplitMergeId
;
GO
IF OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_FgCartonBalance AS SELECT 1 AS c;');
GO
ALTER VIEW MES.vw_FVN_FgCartonBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.QrPayload,h.ContainerCode,h.HandlingUnitStatus,
       c.MaterialLotId,c.PartNo,c.InternalLotNo,c.ProductionLotCode,c.PackedQty,
       c.PackedQty-ISNULL(x.OutQty,0) AS EffectiveQty,
       pk.MinCloseQty,
       CASE WHEN pk.MinCloseQty>0 AND c.PackedQty-ISNULL(x.OutQty,0)<pk.MinCloseQty THEN 1 ELSE 0 END AS IsPartial,
       CASE WHEN h.HandlingUnitStatus='SEALED' AND h.ShippedAtUtc IS NULL AND ml.LotType='FG'
                 AND c.PackedQty-ISNULL(x.OutQty,0)>0
                 AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent n WHERE n.HandlingUnitId=h.HandlingUnitId)=1
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>'RELEASED')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.HandlingUnitId=h.HandlingUnitId AND ct.ReceivedQty<ct.PlannedQty)
            THEN 1 ELSE 0 END AS IsFree
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY (SELECT SUM(e.Quantity) AS OutQty FROM MES.FVN_HandlingUnitMaterialEvent e
             WHERE e.HandlingUnitId=h.HandlingUnitId AND e.MaterialLotId=c.MaterialLotId   /* 372: trừ theo TỪNG LOT của thùng */
               AND e.EventType IN('SPLIT_OUT','MERGE_OUT')) x
OUTER APPLY (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic
             WHERE ic.SiteCode=h.SiteCode AND ic.Code=c.PartNo) pk;
GO
/* ---------- 4. ResolveQr rộng 850 + Label_Resolve theo LabelId ---------- */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr @QrPayload nvarchar(850),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @QrPayload IS NULL THROW 59760,N'QR là bắt buộc.',1;
    DECLARE @r TABLE(MatchKind varchar(24),SubjectType varchar(32),SubjectId bigint,HandlingUnitId bigint NULL,QrPayload nvarchar(850),
                     PartNo nvarchar(100) NULL,EffectiveQty decimal(19,6) NULL,LifecycleState varchar(24) NULL,HandlingUnitStatus varchar(16) NULL);
    INSERT @r SELECT 'HU','HU',v.HandlingUnitId,v.HandlingUnitId,v.QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
              FROM MES.vw_FVN_HandlingUnitCurrent v WHERE v.QrPayload=@QrPayload AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r) AND LEN(@QrPayload)<=120
        INSERT @r SELECT CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_VOUCHER' ELSE 'FG_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_OUTPUT_VOUCHER' ELSE 'FG_OUTPUT_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN vo.VoucherId ELSE p.PalletId END,
                         v.HandlingUnitId,@QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
                  FROM MES.FVN_ProductionOutputPalletVoucher vo
                  JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=vo.VoucherId
                  JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
                  JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=ct.HandlingUnitId
                  WHERE (vo.QrPayload=@QrPayload OR p.QrPayload=@QrPayload) AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r)
    BEGIN
        DECLARE @h binary(32)=CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),@QrPayload)));
        INSERT @r(MatchKind,SubjectType,SubjectId,HandlingUnitId,QrPayload)
        SELECT DISTINCT 'LABEL_SUBJECT',LabelSubjectType,LabelSubjectId,HandlingUnitId,@QrPayload
        FROM MES.FVN_HandlingUnitLabelPrint WHERE QrPayloadHash=@h AND QrPayloadSnapshot=@QrPayload;
    END;
    SELECT * FROM @r ORDER BY HandlingUnitId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Label_Resolve',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Label_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Label_Resolve @LabelId varchar(36),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @LabelId IS NULL OR @LabelId COLLATE Latin1_General_BIN2 NOT LIKE '________-____-____-____-____________' THROW 66620,N'LabelId phải là UUID chữ thường 36 ký tự.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId) THROW 66621,N'LabelId chưa từng được cấp.',1;
    SELECT CONVERT(varchar(24),'HU') AS MatchKind,CONVERT(varchar(32),'HU') AS SubjectType,v.HandlingUnitId AS SubjectId,v.HandlingUnitId,
           v.QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus,h.LabelId
    FROM MES.FVN_HandlingUnit h JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=h.HandlingUnitId
    WHERE h.LabelId=@LabelId AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
END;
GO
/* ---------- 5. Xóa thủ tục không còn thay thế ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_ReissueRemaining',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentPoLine_ReissueRemaining;
IF OBJECT_ID(N'dbo.usp_FVN_377_WidenQr',N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_377_WidenQr;
GO
/* ---------- 6. ComponentHU_ListIssueCandidates: cắt khối combine trên ĐỊNH NGHĨA THẬT (bị vá 237/241); lệch mốc = dừng, không ghi gì ---------- */
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates',N'P'));
IF @Def IS NULL THROW 66630,N'Không đọc được định nghĩa ComponentHU_ListIssueCandidates.',1;
IF CHARINDEX(N'FVN_ComponentLotCombine',@Def)>0
BEGIN
    SET @Def=REPLACE(@Def,NCHAR(13)+NCHAR(10),NCHAR(10));
    DECLARE @s int,@a int,@e int,@n int,@r int;
    /* khối OUTER APPLY ... ) hold */
    SET @s=CHARINDEX(N'SUM(y.Quantity) AS HeldQty',@Def);
    IF @s=0 THROW 66631,N'Lệch mốc: không thấy khối hold.',1;
    SET @r=CHARINDEX(REVERSE(N'OUTER APPLY'),REVERSE(LEFT(@Def,@s)));
    SET @e=CHARINDEX(N') hold',@Def,@s);
    IF @r=0 OR @e=0 THROW 66632,N'Lệch mốc: khối hold không đủ đầu/cuối.',1;
    SET @a=@s-@r-LEN(N'OUTER APPLY')+2;
    SET @e=@e+LEN(N') hold');
    SET @Def=STUFF(@Def,@a,@e-@a,N'');
    /* khối OUTER APPLY ... ) lotHold */
    SET @s=CHARINDEX(N'SUM(y.Quantity) AS LotHeldQty',@Def);
    IF @s=0 THROW 66633,N'Lệch mốc: không thấy khối lotHold.',1;
    SET @r=CHARINDEX(REVERSE(N'OUTER APPLY'),REVERSE(LEFT(@Def,@s)));
    SET @e=CHARINDEX(N') lotHold',@Def,@s);
    IF @r=0 OR @e=0 THROW 66634,N'Lệch mốc: khối lotHold không đủ đầu/cuối.',1;
    SET @a=@s-@r-LEN(N'OUTER APPLY')+2;
    SET @e=@e+LEN(N') lotHold');
    SET @Def=STUFF(@Def,@a,@e-@a,N'');
    /* cột: giữ tên/kiểu, giá trị không còn bị combine giữ */
    IF CHARINDEX(N'ISNULL(hold.HeldQty,0) AS HeldByOpenCombineQty',@Def)=0 OR CHARINDEX(N'b.PartNotIssuedQty-ISNULL(hold.HeldQty,0) AS PartFreeQty',@Def)=0
       OR CHARINDEX(N'hold.OpenCombineNo',@Def)=0 OR CHARINDEX(N'ISNULL(lotHold.LotHeldQty,0) AS LotHeldQty',@Def)=0
        THROW 66635,N'Lệch mốc: danh sách cột combine không như dự kiến.',1;
    SET @Def=REPLACE(@Def,N'ISNULL(hold.HeldQty,0)=0',N'1=1');   /* CanSplit: không còn combine giữ thì điều kiện luôn đúng */
    SET @Def=REPLACE(@Def,N'ISNULL(hold.HeldQty,0) AS HeldByOpenCombineQty',N'CONVERT(decimal(19,6),0) AS HeldByOpenCombineQty');
    SET @Def=REPLACE(@Def,N'b.PartNotIssuedQty-ISNULL(hold.HeldQty,0) AS PartFreeQty',N'b.PartNotIssuedQty AS PartFreeQty');
    SET @Def=REPLACE(@Def,N'hold.OpenCombineNo',N'CONVERT(nvarchar(400),NULL) AS OpenCombineNo');
    SET @Def=REPLACE(@Def,N'ISNULL(lotHold.LotHeldQty,0) AS LotHeldQty',N'CONVERT(decimal(19,6),0) AS LotHeldQty');
    IF CHARINDEX(N'hold.',@Def)>0 OR CHARINDEX(N'FVN_ComponentLotCombine',@Def)>0 OR CHARINDEX(N'lotHold.',@Def)>0
    BEGIN
        SELECT t.Token,SUBSTRING(@Def,CASE WHEN t.Pos>100 THEN t.Pos-100 ELSE 1 END,260) AS Snippet
        FROM (VALUES(N'hold.',CHARINDEX(N'hold.',@Def)),(N'FVN_ComponentLotCombine',CHARINDEX(N'FVN_ComponentLotCombine',@Def)),
                    (N'lotHold.',CHARINDEX(N'lotHold.',@Def))) t(Token,Pos) WHERE t.Pos>0;
        THROW 66636,N'Sau khi cắt vẫn còn tham chiếu combine (xem result set ngay trên: Token/Snippet); chưa ghi gì.',1;
    END;
    SET @n=CHARINDEX(N'CREATE',@Def);
    IF @n>0 AND (CHARINDEX(N'ALTER',@Def)=0 OR CHARINDEX(N'CREATE',@Def)<CHARINDEX(N'ALTER',@Def)) SET @Def=STUFF(@Def,@n,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
    SELECT N'ListIssueCandidates: đã cắt khối combine' AS Result;
END
ELSE SELECT N'ListIssueCandidates: không còn tham chiếu combine' AS Result;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='383')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('383',N'FVN dependents of 380 removed; component receipt by HU/LabelId; ResolveQr 850; Label_Resolve');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='383';
GO
