/* 381 - Tem linh kiện trước nhận hàng = HU AWAITING_RECEIPT có LabelId (UNIFIED_LABEL_STANDARD §4, §5; HANDLING_UNIT_LIFECYCLE).
   QUYẾT ĐỊNH CHỦ DỰ ÁN: hệ tem cũ của FVN_ComponentLot (QR lot|tem "FVN1|<lô>|<STT>", FVN_ComponentLotLabelHistory,
   FVN_ComponentLabelClaim, FVN_ComponentTagReissue) và FVN_ProductionOrderLabel bị loại bỏ; HU được tạo NGAY KHI IN TEM.
   MIGRATION NÀY CHỈ THÊM (additive), chưa xóa gì, chưa đổi Release/Reissue (việc của 382 sau khi chạy thử 381):
   1. FVN_ComponentLot: thêm HandlingUnitId, LabelId (unique có lọc, FK); nới QrPayload lên 850 (bản sao QR của HU, không còn dựng lot|tem).
   2. MES.ufn_FVN_QrV3Json: giải mã phần JSON của QR v3 (chỉ để SQL ĐỐI CHIẾU nội dung; SQL không dựng QR). Chỉ ASCII: ký tự ngoài ASCII
      làm lệch so sánh và bị từ chối (fail-closed).
   3. Kiểu bảng MES.tt_FVN_LabelQr (LabelId, QrPayload) để C# gửi QR đã dựng.
   4. MES.usp_FVN_ComponentPoLine_LabelPlanCore (nội bộ): tính kế hoạch tem còn thiếu của một dòng PO vào #Plan(Seq,TemOrdinal,LotNo,Qty).
   5. MES.usp_FVN_ComponentPO_PlanLabels: trả kế hoạch tem (LOT, số lượng, đơn vị, khóa idempotency) và CẤP LabelId qua usp_FVN_Label_Allocate.
      C# gọi FvnLabelIssuer.Issue với đúng PlanKey => cùng LabelId, dựng QR v3 (labelCategory=COMPONENT, labelType=CARTON, một LOT).
   6. MES.usp_FVN_ComponentPO_IssueLabels: nhận QR từ C#, ĐỐI CHIẾU với kế hoạch (LabelId, Site, PartNo, LOT, số lượng, đơn vị), rồi trong MỘT giao dịch
      tạo MaterialLot RAW (nếu chưa), ComponentLot, HU (OPEN) + nội dung + vòng đời AWAITING_RECEIPT + sự kiện HU_CREATED.
      Không có QR hợp lệ cho mọi tem trong kế hoạch => không tạo gì. Chạy lại cùng kế hoạch khi đã phát hành xong => kế hoạch rỗng, không làm gì.
   TemNo chỉ còn là số thứ tự trong LOT (không phải danh tính); danh tính tem là LabelId.
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 374, 376, 378. Rollback: Rollback/381_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66500,N'Migration 381 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT compatibility_level FROM sys.databases WHERE name=DB_NAME())<130
    THROW 66503,N'Cần compatibility level >= 130 (ISJSON/JSON_VALUE/OPENJSON) để đối chiếu nội dung QR v3.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('374','376','378'))<>3
    THROW 66501,N'Cần migrations 374, 376 và 378 trước 381.',1;
IF OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentPackSpec',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_AllocateSupplierId5',N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_AllocateItemId5',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL
    THROW 66502,N'Thiếu đối tượng nền (ComponentLot/PackSpec/AllocateSupplierId5/AllocateItemId5/HandlingUnit_Transition/QrV3Check).',1;
GO

/* ---------- 1. Cột liên kết HU/LabelId trên ComponentLot ---------- */
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'HandlingUnitId') IS NULL ALTER TABLE MES.FVN_ComponentLot ADD HandlingUnitId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'LabelId') IS NULL ALTER TABLE MES.FVN_ComponentLot ADD LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentLot_HandlingUnit')
    ALTER TABLE MES.FVN_ComponentLot WITH CHECK ADD CONSTRAINT FK_FVN_ComponentLot_HandlingUnit FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentLot_LabelIdentity')
    ALTER TABLE MES.FVN_ComponentLot WITH CHECK ADD CONSTRAINT FK_FVN_ComponentLot_LabelIdentity FOREIGN KEY(LabelId) REFERENCES MES.FVN_LabelIdentity(LabelId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_ComponentLot_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ComponentLot'))
    CREATE UNIQUE INDEX UX_FVN_ComponentLot_LabelId ON MES.FVN_ComponentLot(LabelId) WHERE LabelId IS NOT NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_ComponentLot_HandlingUnitId' AND object_id=OBJECT_ID(N'MES.FVN_ComponentLot'))
    CREATE UNIQUE INDEX UX_FVN_ComponentLot_HandlingUnitId ON MES.FVN_ComponentLot(HandlingUnitId) WHERE HandlingUnitId IS NOT NULL;
GO
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'QrPayload')<1700   /* nvarchar(850) = 1700 byte; chỉ tăng độ dài, giữ NOT NULL + index UX_MES_FVN_ComponentLot_Qr */
    ALTER TABLE MES.FVN_ComponentLot ALTER COLUMN QrPayload nvarchar(850) NOT NULL;
GO

/* ---------- 2. Giải mã JSON của QR v3 (chỉ đối chiếu) ---------- */
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Json',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_QrV3Json(@Qr nvarchar(850)) RETURNS varchar(max) AS BEGIN RETURN NULL; END;');
GO
ALTER FUNCTION MES.ufn_FVN_QrV3Json(@Qr nvarchar(850))
RETURNS varchar(max)
AS
BEGIN
    IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,NULL)=0 RETURN NULL;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),SUBSTRING(@Qr,5,850)),'-','+'),'_','/');
    SET @B64=@B64+REPLICATE('=',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'' AS xml).value('xs:base64Binary(sql:variable("@B64"))','varbinary(max)');
    DECLARE @Json varchar(max)=CONVERT(varchar(max),@Bin);
    IF ISJSON(@Json)<>1 RETURN NULL;
    RETURN @Json;
END;
GO

/* ---------- 3. Kiểu bảng QR do C# gửi ---------- */
IF TYPE_ID(N'MES.tt_FVN_LabelQr') IS NULL
    CREATE TYPE MES.tt_FVN_LabelQr AS TABLE(LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NOT NULL PRIMARY KEY, QrPayload nvarchar(850) NOT NULL);
GO

/* ---------- 4. Lõi kế hoạch tem của một dòng PO ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_LabelPlanCore',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPoLine_LabelPlanCore AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_LabelPlanCore
    @PurchaseOrderLineId bigint, @SupplierId5 char(5), @LotIssueDate date
AS
BEGIN
    /* Yêu cầu: bảng tạm #Plan(PurchaseOrderLineId bigint, Seq int, TemOrdinal int, LotNo nvarchar(120), Qty decimal(18,3)) do bên gọi tạo.
       Không ghi dữ liệu nghiệp vụ; chỉ xin ItemId5 (idempotent theo Site+Part). */
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30),@Part nvarchar(100),@Supplier nvarchar(60),@OrderQty decimal(18,3),@Short decimal(18,3);
    SELECT @Site=l.SiteCode,@Part=l.PartNo,@OrderQty=l.OrderQty,@Short=ISNULL(l.ShortClosedQty,0),@Supplier=po.SupplierCode
    FROM MES.FVN_ComponentPurchaseOrderLine l JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
    WHERE l.PurchaseOrderLineId=@PurchaseOrderLineId;
    IF @Site IS NULL THROW 66510,N'Không tìm thấy dòng PO.',1;

    DECLARE @Remaining decimal(18,3)=@OrderQty-@Short-ISNULL((SELECT SUM(IssuedQty) FROM MES.FVN_ComponentLot
                                                              WHERE PurchaseOrderLineId=@PurchaseOrderLineId AND Status<>'CANCELLED'),0);
    IF @Remaining<=0 RETURN;

    DECLARE @Pack decimal(18,3);
    SELECT TOP(1) @Pack=s.PackQty FROM MES.FVN_ComponentPackSpec s
    WHERE s.SiteCode=@Site AND s.PartNo=@Part AND s.IsActive=1 AND s.SupplierCode IN(@Supplier,N'')
    ORDER BY CASE WHEN s.SupplierCode=N'' THEN 1 ELSE 0 END;
    IF @Pack IS NULL OR @Pack<=0 THROW 66511,N'Chưa có quy cách đóng gói đang hiệu lực cho mã hàng.',1;
    DECLARE @Count int=CONVERT(int,CEILING(@Remaining/@Pack));
    IF @Count>5000 THROW 66512,N'Quy cách đóng gói quá nhỏ so với số lượng cần in: vượt 5000 tem cho một dòng.',1;

    DECLARE @ItemId5 char(5);
    EXEC MES.usp_FVN_AllocateItemId5 @SiteCode=@Site,@PartNo=@Part,@ItemId5=@ItemId5 OUTPUT;
    DECLARE @BaseLot nvarchar(120)=CONVERT(char(6),@LotIssueDate,12)+@SupplierId5+@ItemId5;
    DECLARE @Used int=(SELECT COUNT(*) FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId=@PurchaseOrderLineId);  /* tem đã hủy vẫn tính: số thứ tự không tái sử dụng */
    DECLARE @K int=1;
    WHILE @K<=@Count
    BEGIN
        INSERT #Plan(PurchaseOrderLineId,Seq,TemOrdinal,LotNo,Qty)
        VALUES(@PurchaseOrderLineId,@K,@Used+@K,@BaseLot,CASE WHEN @K<@Count THEN @Pack ELSE @Remaining-@Pack*(@Count-1) END);
        SET @K+=1;
    END;
END;
GO

/* ---------- 5. Kế hoạch + cấp LabelId ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_PlanLabels',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_PlanLabels AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PlanLabels
    @PurchaseOrderId bigint, @ActorCode nvarchar(128), @LotIssueDate date=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 66520,N'PurchaseOrderId và ActorCode là bắt buộc.',1;
    SET @LotIssueDate=ISNULL(@LotIssueDate,CONVERT(date,GETDATE()));
    DECLARE @Status varchar(20),@Supplier nvarchar(60),@Site nvarchar(30);
    SELECT @Status=Status,@Supplier=SupplierCode,@Site=SiteCode FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId=@PurchaseOrderId;
    IF @Status IS NULL THROW 66521,N'Không tìm thấy PO.',1;
    IF @Status NOT IN('RELEASED','PARTIALLY_RECEIVED') THROW 66522,N'Chỉ PO đã phát hành (RELEASED/PARTIALLY_RECEIVED) mới in tem.',1;

    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    CREATE TABLE #Plan(PurchaseOrderLineId bigint NOT NULL,Seq int NOT NULL,TemOrdinal int NOT NULL,LotNo nvarchar(120) NOT NULL,Qty decimal(18,3) NOT NULL);
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;
        DECLARE @Sup5 char(5),@Line bigint;
        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode=@Supplier,@SupplierId5=@Sup5 OUTPUT;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT PurchaseOrderLineId FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId=@PurchaseOrderId ORDER BY [LineNo];
        OPEN c; FETCH NEXT FROM c INTO @Line;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_ComponentPoLine_LabelPlanCore @PurchaseOrderLineId=@Line,@SupplierId5=@Sup5,@LotIssueDate=@LotIssueDate;
            FETCH NEXT FROM c INTO @Line;
        END;
        CLOSE c; DEALLOCATE c;

        /* Cấp LabelId idempotent theo (dòng PO, thứ tự tem). */
        CREATE TABLE #Out(PurchaseOrderLineId bigint,Seq int,PlanKey nvarchar(180),LabelId varchar(36));
        DECLARE @L bigint,@S int,@O int,@Key nvarchar(180),@Id varchar(36);
        DECLARE d CURSOR LOCAL FAST_FORWARD FOR SELECT PurchaseOrderLineId,Seq,TemOrdinal FROM #Plan ORDER BY PurchaseOrderLineId,Seq;
        OPEN d; FETCH NEXT FROM d INTO @L,@S,@O;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @Key=N'COMPPO-LINE:'+CONVERT(nvarchar(20),@L)+N':'+CONVERT(nvarchar(10),@O);
            EXEC MES.usp_FVN_Label_Allocate @SiteCode=@Site,@LabelCategory='COMPONENT',@LabelType='CARTON',@IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@Id OUTPUT;
            INSERT #Out VALUES(@L,@S,@Key,@Id);
            FETCH NEXT FROM d INTO @L,@S,@O;
        END;
        CLOSE d; DEALLOCATE d;
        IF @own=1 COMMIT TRANSACTION;

        SELECT p.PurchaseOrderLineId,l.[LineNo],p.Seq,p.TemOrdinal AS TemNo,o.PlanKey,o.LabelId,@Site AS SiteCode,l.PartNo,p.LotNo,p.Qty,
               ISNULL(NULLIF(LTRIM(RTRIM(l.UnitCode)),N''),N'PCS') AS Uom,@Supplier AS SupplierCode,@LotIssueDate AS LotIssueDate
        FROM #Plan p JOIN #Out o ON o.PurchaseOrderLineId=p.PurchaseOrderLineId AND o.Seq=p.Seq
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
        ORDER BY l.[LineNo],p.Seq;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','c')>=0 CLOSE c; IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF CURSOR_STATUS('local','d')>=0 CLOSE d; IF CURSOR_STATUS('local','d')>-3 DEALLOCATE d;
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ---------- 6. Phát hành tem = tạo HU AWAITING_RECEIPT ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_IssueLabels AS RETURN 0;');
GO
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
            SET @Json=MES.ufn_FVN_QrV3Json(@Qr);
            IF @Json IS NULL
               OR JSON_VALUE(@Json,'$.labelCategory')<>'COMPONENT' OR JSON_VALUE(@Json,'$.labelType')<>'CARTON'
               OR JSON_VALUE(@Json,'$.site') COLLATE Latin1_General_BIN2<>@Site COLLATE Latin1_General_BIN2
               OR JSON_VALUE(@Json,'$.partNo') COLLATE Latin1_General_BIN2<>@Part COLLATE Latin1_General_BIN2
               OR (SELECT COUNT(*) FROM OPENJSON(@Json,'$.contents'))<>1
               OR NOT EXISTS(SELECT 1 FROM OPENJSON(@Json,'$.contents') WITH(lotNo nvarchar(120) '$.lotNo',quantity decimal(19,6) '$.quantity',uom nvarchar(20) '$.uom') x
                             WHERE x.lotNo COLLATE Latin1_General_BIN2=@Lot COLLATE Latin1_General_BIN2 AND x.quantity=@Qty AND x.uom COLLATE Latin1_General_BIN2=@Uom COLLATE Latin1_General_BIN2)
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

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('381',N'FVN component PO labels as AWAITING_RECEIPT handling units');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381';
GO
