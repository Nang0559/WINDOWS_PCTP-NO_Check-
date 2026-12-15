/*
 Migration 290: thành phẩm (FG) - TÁCH THÙNG THẬT và CHỨNG TỪ GHÉP LOT khi giao hàng, mức THÙNG (HandlingUnit). Không tách/ghép pallet.
 Chạy sau 289. SQL Server 2016. Chưa chạy trên SQL Server trong phiên soạn thảo. Rollback: Rollback/290_ROLLBACK.sql.

 1. Tách thùng thật: MES.usp_FVN_FgHU_SplitMulti. Thùng SEALED chưa giao, chưa bị claim, còn nguyên (đã nhận đủ vào kho FG nếu đi qua 251/252)
    tách N phần (2..10), tổng = SL hiệu lực của thùng. Thùng gốc giữ phần 1; mỗi phần còn lại là HU BOX mới, SEALED, QR "FVN-HU:<uid>"
    (quét giao theo đường 156 như mọi thùng). Lineage dùng lại bảng của migration 226 (FVN_HandlingUnitSplitMerge + SPLIT_OUT/SPLIT_IN).
    PackedQty của thùng gốc KHÔNG sửa; SL hiệu lực = PackedQty - SPLIT_OUT - MERGE_OUT (giống linh kiện). Sổ cái tồn không đổi
    (cùng LOT, cùng vị trí). Quét giao thùng gốc sau khi tách phải đủ SL hiệu lực (vá usp_FVN_Delivery_ScanAndAllocate).
 2. Chứng từ ghép LOT FG: MES.FVN_FgLotCombine / FVN_FgLotCombineLine (mẫu migration 233). Thùng nguồn không đổi, KHÔNG có HU nhiều LOT
    (FVN_HandlingUnitContent chỉ cho một LOT / HU). Mỗi dòng = một thùng nguyên + SL. QR chứng từ: FVNF|<id>.
 3. MES.usp_FVN_Delivery_RecordFgLotCombine: chạy khi bấm IN tem ghép ở phiếu giao (phiên MES). Với từng dòng giao có > 1 LOT:
    thùng đã quét QR trong phiên được đưa vào chứng từ; phần còn lại (quét QR kiểu cũ theo LOT) lấy từ thùng FG tự do theo FIFO,
    thùng cuối không vừa thì TÁCH THẬT. Lặp lại IN không tạo trùng (chuỗi LOT không đổi => trả lại chứng từ cũ).
 4. Thùng nằm trong chứng từ OPEN bị giữ: không tách, không quét giao riêng lẻ. Khi toàn bộ allocation của dòng giao POSTED,
    chứng từ chuyển ISSUED và thùng chuyển SHIPPED.
 THROW 61930-61959.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61930,N'Migration 290 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='289') THROW 61931,N'Phải chạy migration 289 trước 290.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='290') THROW 61932,N'Migration 290 đã được ghi nhận. Không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitDeliveryClaim',N'U') IS NULL OR OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P') IS NULL
    THROW 61933,N'Thiếu lineage 226, sự kiện thùng, claim giao thùng (156) hoặc usp_FVN_Delivery_ScanAndAllocate.',1;
GO

/* ==================== 1. Chứng từ ghép LOT FG ==================== */
IF OBJECT_ID(N'MES.FVN_FgLotCombine',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_FgLotCombine
    (
        FgLotCombineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_FgLotCombine PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        CombineNo AS CONVERT(nvarchar(20),N'GF'+RIGHT(N'00000000'+CONVERT(nvarchar(20),FgLotCombineId),8)) PERSISTED,
        QrPayload AS CONVERT(nvarchar(40),N'FVNF|'+CONVERT(nvarchar(20),FgLotCombineId)) PERSISTED,
        DeliverySessionId uniqueidentifier NOT NULL,
        DeliverySessionLineId bigint NOT NULL,
        TotalQty decimal(19,6) NOT NULL,
        LotCount int NOT NULL,
        LotChain nvarchar(1000) NOT NULL,
        PackQty decimal(19,6) NULL,
        Status varchar(8) NOT NULL CONSTRAINT DF_FVN_FgLotCombine_Status DEFAULT('OPEN'),
        IdempotencyKey nvarchar(180) NOT NULL,
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_FgLotCombine_At DEFAULT(SYSUTCDATETIME()),
        ClosedAtUtc datetime2(3) NULL,
        VoidReason nvarchar(400) NULL,
        CONSTRAINT UQ_FVN_FgLotCombine_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT CK_FVN_FgLotCombine_Status CHECK(Status IN('OPEN','ISSUED','VOID')),
        CONSTRAINT CK_FVN_FgLotCombine_Qty CHECK(TotalQty>0 AND LotCount>=2),
        CONSTRAINT FK_FVN_FgLotCombine_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT FK_FVN_FgLotCombine_Line FOREIGN KEY(DeliverySessionLineId) REFERENCES MES.FVN_DeliverySessionLine(DeliverySessionLineId)
    );
    CREATE UNIQUE INDEX UX_FVN_FgLotCombine_ActiveLine ON MES.FVN_FgLotCombine(DeliverySessionLineId) WHERE Status<>'VOID';
END;
GO
IF OBJECT_ID(N'MES.FVN_FgLotCombineLine',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_FgLotCombineLine
    (
        FgLotCombineLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_FgLotCombineLine PRIMARY KEY,
        FgLotCombineId bigint NOT NULL,
        LineSeq int NOT NULL,
        HandlingUnitId bigint NOT NULL,
        MaterialLotId bigint NOT NULL,
        Qty decimal(19,6) NOT NULL,
        Source varchar(12) NOT NULL,
        CONSTRAINT UQ_FVN_FgLotCombineLine_Seq UNIQUE(FgLotCombineId,LineSeq),
        CONSTRAINT UQ_FVN_FgLotCombineLine_HU UNIQUE(FgLotCombineId,HandlingUnitId),
        CONSTRAINT FK_FVN_FgLotCombineLine_Header FOREIGN KEY(FgLotCombineId) REFERENCES MES.FVN_FgLotCombine(FgLotCombineId),
        CONSTRAINT FK_FVN_FgLotCombineLine_HU FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_FgLotCombineLine_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
        CONSTRAINT CK_FVN_FgLotCombineLine_Qty CHECK(Qty>0),
        CONSTRAINT CK_FVN_FgLotCombineLine_Source CHECK(Source IN('SCANNED','FIFO_WHOLE','FIFO_SPLIT'))
    );
    CREATE INDEX IX_FVN_FgLotCombineLine_HU ON MES.FVN_FgLotCombineLine(HandlingUnitId);
END;
GO

/* ==================== 2. SL hiệu lực của thùng FG ==================== */
IF OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_FgCartonBalance;
GO
CREATE VIEW MES.vw_FVN_FgCartonBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.QrPayload,h.ContainerCode,h.HandlingUnitStatus,
       c.MaterialLotId,c.PartNo,c.InternalLotNo,c.ProductionLotCode,c.PackedQty,
       c.PackedQty-ISNULL(x.OutQty,0) AS EffectiveQty,
       pk.MinCloseQty,
       CASE WHEN pk.MinCloseQty>0 AND c.PackedQty-ISNULL(x.OutQty,0)<pk.MinCloseQty THEN 1 ELSE 0 END AS IsPartial,
       CASE WHEN h.HandlingUnitStatus='SEALED' AND h.ShippedAtUtc IS NULL AND ml.LotType='FG'
                 AND c.PackedQty-ISNULL(x.OutQty,0)>0
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>'RELEASED')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y JOIN MES.FVN_FgLotCombine g ON g.FgLotCombineId=y.FgLotCombineId
                                WHERE y.HandlingUnitId=h.HandlingUnitId AND g.Status='OPEN')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.HandlingUnitId=h.HandlingUnitId AND ct.ReceivedQty<ct.PlannedQty)
            THEN 1 ELSE 0 END AS IsFree
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY (SELECT SUM(e.Quantity) AS OutQty FROM MES.FVN_HandlingUnitMaterialEvent e
             WHERE e.HandlingUnitId=h.HandlingUnitId AND e.EventType IN('SPLIT_OUT','MERGE_OUT')) x
OUTER APPLY (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic
             WHERE ic.SiteCode=h.SiteCode AND ic.Code=c.PartNo) pk;
GO

/* ==================== 3. Tách thùng FG thật ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgHU_SplitMulti AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_SplitMulti
    @SiteCode nvarchar(30),@SourceQrPayload nvarchar(120),@QuantityList nvarchar(400),
    @Reason nvarchar(400),@ActorCode nvarchar(128),@IdempotencyKey nvarchar(170),
    @FirstNewHuId bigint=NULL OUTPUT,@ReturnResult bit=1
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @SourceQrPayload=NULLIF(LTRIM(RTRIM(@SourceQrPayload)),N'');
    SET @QuantityList=NULLIF(LTRIM(RTRIM(@QuantityList)),N'');
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @SiteCode=N'' OR @SourceQrPayload IS NULL OR @QuantityList IS NULL OR @Reason IS NULL OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 61934,N'Site, QR thùng, danh sách SL, lý do, người thao tác và khóa idempotency là bắt buộc.',1;

    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(@QuantityList,N';',N'</i><i>')+N'</i></r>');
    DECLARE @Part TABLE(Seq int NOT NULL PRIMARY KEY,Qty decimal(19,6) NULL);
    INSERT @Part(Seq,Qty)
    SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1','int'),
           TRY_CONVERT(decimal(19,6),LTRIM(RTRIM(T.C.value('.','nvarchar(60)'))))
    FROM @Xml.nodes('/r/i') T(C);
    DECLARE @Parts int=(SELECT COUNT(*) FROM @Part);
    IF @Parts NOT BETWEEN 2 AND 10 THROW 61935,N'Tách thùng phải chia thành 2 đến 10 phần.',1;
    IF EXISTS(SELECT 1 FROM @Part WHERE Qty IS NULL OR Qty<=0 OR Qty<>ROUND(Qty,0))
        THROW 61936,N'Mỗi phần tách phải là số nguyên dương.',1;

    DECLARE @Out TABLE(Seq int NOT NULL PRIMARY KEY,HandlingUnitId bigint NOT NULL);
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey+N':2')
        BEGIN
            INSERT @Out(Seq,HandlingUnitId)
            SELECT p.Seq,t.HandlingUnitId
            FROM @Part p
            JOIN MES.FVN_HandlingUnitSplitMerge m ON m.IdempotencyKey=@IdempotencyKey+N':'+CONVERT(nvarchar(10),p.Seq) AND m.OperationType='SPLIT' AND m.Status='POSTED'
            JOIN MES.FVN_HandlingUnitSplitMergeLine s ON s.SplitMergeId=m.SplitMergeId AND s.LineRole='SOURCE' AND s.Quantity=p.Qty
            JOIN MES.FVN_HandlingUnit sh ON sh.HandlingUnitId=s.HandlingUnitId AND sh.QrPayload=@SourceQrPayload
            JOIN MES.FVN_HandlingUnitSplitMergeLine t ON t.SplitMergeId=m.SplitMergeId AND t.LineRole='TARGET'
            WHERE p.Seq>=2;
            IF (SELECT COUNT(*) FROM @Out)<>@Parts-1
               OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE IdempotencyKey=@IdempotencyKey+N':'+CONVERT(nvarchar(10),@Parts+1))
                THROW 61937,N'Khóa idempotency tách thùng đã dùng cho thùng / số lượng khác.',1;
            INSERT @Out(Seq,HandlingUnitId) SELECT 1,HandlingUnitId FROM MES.FVN_HandlingUnit WHERE SiteCode=@SiteCode AND QrPayload=@SourceQrPayload;
            SELECT @FirstNewHuId=HandlingUnitId FROM @Out WHERE Seq=2;
            COMMIT TRANSACTION;
            GOTO ReturnResult;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE IdempotencyKey LIKE @IdempotencyKey+N':%')
            THROW 61937,N'Khóa idempotency tách thùng đã dùng cho thùng / số lượng khác.',1;

        DECLARE @Lock int,@Resource nvarchar(255)=N'FVN_HU_SPLITMERGE:'+@SourceQrPayload;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 61938,N'Không khóa được thùng cần tách, thử lại sau.',1;

        DECLARE @HuId bigint,@PartNo nvarchar(100),@LotId bigint,@LotNo nvarchar(120),@Prod nvarchar(120),@Eff decimal(19,6),
                @Free bit,@Rows int,@LotType varchar(12);
        SELECT @HuId=h.HandlingUnitId FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) WHERE h.SiteCode=@SiteCode AND h.QrPayload=@SourceQrPayload;
        IF @HuId IS NULL THROW 61939,N'Không tìm thấy QR thùng trong Site này.',1;
        SELECT @Rows=COUNT(*) FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HuId;
        IF @Rows<>1 THROW 61940,N'Chỉ tách được thùng chứa đúng một LOT.',1;
        SELECT @PartNo=PartNo,@LotId=MaterialLotId,@LotNo=LotNo,@Prod=ProductionLotCode,@Eff=EffectiveQty,@Free=IsFree
        FROM (SELECT b.PartNo,b.MaterialLotId,b.InternalLotNo AS LotNo,b.ProductionLotCode,b.EffectiveQty,b.IsFree
              FROM MES.vw_FVN_FgCartonBalance b WHERE b.HandlingUnitId=@HuId) q;
        SELECT @LotType=LotType FROM MES.FVN_MaterialLot WHERE MaterialLotId=@LotId;
        IF @LotType<>'FG' THROW 61941,N'Chỉ tách thùng thành phẩm (FG). Linh kiện dùng usp_FVN_ComponentHU_SplitMulti.',1;
        IF ISNULL(@Free,0)=0
            THROW 61942,N'Thùng không tách được: chưa SEALED, đã giao / bị claim giao, đang trong chứng từ ghép chưa dùng, hoặc chưa được kho nhận đủ.',1;
        IF (SELECT SUM(Qty) FROM @Part)<>@Eff
            THROW 61943,N'Tổng SL các phần tách phải bằng đúng SL hiện có của thùng.',1;
        IF LEN(@LotNo)+4>50 THROW 61944,N'LOT quá dài để in tem tách (LOT + 4 chữ số tối đa 50 ký tự).',1;

        DECLARE @Seq int=2,@Qty decimal(19,6),@OpId bigint,@SrcLine bigint,@Uid uniqueidentifier,@Code nvarchar(80),@Qr nvarchar(120),
                @TgtHu bigint,@TgtLine bigint;
        WHILE @Seq<=@Parts
        BEGIN
            SELECT @Qty=Qty FROM @Part WHERE Seq=@Seq;
            INSERT MES.FVN_HandlingUnitSplitMerge(SiteCode,OperationType,Reason,ActorCode,IdempotencyKey)
            VALUES(@SiteCode,'SPLIT',@Reason,@ActorCode,@IdempotencyKey+N':'+CONVERT(nvarchar(10),@Seq));
            SET @OpId=SCOPE_IDENTITY();
            INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
            VALUES(@OpId,1,'SOURCE',@HuId,@SiteCode,@PartNo,@LotId,@Qty);
            SET @SrcLine=SCOPE_IDENTITY();

            SET @Uid=NEWID(); SET @Code=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N''); SET @Qr=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);
            INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
            VALUES(@Uid,@SiteCode,@Code,@Qr,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
            SET @TgtHu=SCOPE_IDENTITY();
            INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
            VALUES(@TgtHu,@LotId,@PartNo,@LotNo,@Prod,@Qty,@ActorCode);
            INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
            VALUES(@OpId,2,'TARGET',@TgtHu,@SiteCode,@PartNo,@LotId,@Qty);
            SET @TgtLine=SCOPE_IDENTITY();

            INSERT MES.FVN_HandlingUnitMaterialEvent(HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,ReferenceNo,IdempotencyKey,ActorCode,SplitMergeLineId)
            VALUES(@HuId,@SiteCode,@PartNo,@LotId,'SPLIT_OUT',@Qty,CONVERT(nvarchar(80),@OpId),
                   N'SM:'+CONVERT(nvarchar(20),@OpId)+N':'+CONVERT(nvarchar(20),@SrcLine)+N':SPLIT_OUT',@ActorCode,@SrcLine),
                  (@TgtHu,@SiteCode,@PartNo,@LotId,'SPLIT_IN',@Qty,CONVERT(nvarchar(80),@OpId),
                   N'SM:'+CONVERT(nvarchar(20),@OpId)+N':'+CONVERT(nvarchar(20),@TgtLine)+N':SPLIT_IN',@ActorCode,@TgtLine);
            UPDATE MES.FVN_HandlingUnitSplitMerge SET Status='POSTED' WHERE SplitMergeId=@OpId;
            INSERT @Out(Seq,HandlingUnitId) VALUES(@Seq,@TgtHu);
            IF @Seq=2 SET @FirstNewHuId=@TgtHu;
            SET @Seq+=1;
        END;
        INSERT @Out(Seq,HandlingUnitId) VALUES(1,@HuId);
        IF (SELECT EffectiveQty FROM MES.vw_FVN_FgCartonBalance WHERE HandlingUnitId=@HuId)<>(SELECT Qty FROM @Part WHERE Seq=1)
            THROW 61945,N'Sau khi tách, SL còn lại của thùng gốc không khớp phần 1.',1;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
ReturnResult:
    IF @ReturnResult=1
        SELECT o.Seq,h.HandlingUnitId,h.ContainerCode,h.QrPayload,b.PartNo,b.InternalLotNo,b.ProductionLotCode,b.EffectiveQty AS Quantity
        FROM @Out o JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=o.HandlingUnitId
        JOIN MES.vw_FVN_FgCartonBalance b ON b.HandlingUnitId=o.HandlingUnitId
        ORDER BY o.Seq;
END;
GO

/* ==================== 4. Thông tin thùng + dữ liệu tem (11 cột như GHEPLOT) ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgHU_Get',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgHU_Get AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_Get @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId,b.QrPayload,b.ContainerCode,b.PartNo,b.InternalLotNo,b.ProductionLotCode,b.PackedQty,b.EffectiveQty,
           b.MinCloseQty,b.IsPartial,b.IsFree,b.HandlingUnitStatus
    FROM MES.vw_FVN_FgCartonBalance b WHERE b.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode))) AND b.QrPayload=LTRIM(RTRIM(@QrPayload));
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgHU_LabelData',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgHU_LabelData AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_LabelData @SiteCode nvarchar(30),@QrList nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(@SiteCode)));
    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(ISNULL(@QrList,N''),N';',N'</i><i>')+N'</i></r>');
    CREATE TABLE #Out(Seq int NOT NULL,Model nvarchar(48) NULL,ShiftCode nvarchar(10) NULL,Quantity9 numeric(18,0) NOT NULL,DocDate nvarchar(16) NULL,
        ItemCode nvarchar(100) NOT NULL,ItemName nvarchar(200) NULL,ItemLotCode nvarchar(600) NOT NULL,EmployeeCode nvarchar(24) NOT NULL,
        Group1 nvarchar(10) NOT NULL,DeptName nvarchar(50) NOT NULL,QRCODE nvarchar(256) NULL);
    INSERT #Out(Seq,Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE)
    SELECT t.Seq,pp.ModelCode,SUBSTRING(b.InternalLotNo,12,1),CONVERT(numeric(18,0),b.EffectiveQty),
           RIGHT(LEFT(b.InternalLotNo,6),2)+N'/'+SUBSTRING(b.InternalLotNo,3,2)+N'/'+LEFT(b.InternalLotNo,2),
           b.PartNo,b.InternalLotNo+RIGHT(N'0000'+CONVERT(nvarchar(20),CONVERT(bigint,b.EffectiveQty)),4),N'',N'',N'',b.QrPayload
    FROM (SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1','int') AS Seq,LTRIM(RTRIM(T.C.value('.','nvarchar(120)'))) AS Qr
          FROM @Xml.nodes('/r/i') T(C)) t
    JOIN MES.vw_FVN_FgCartonBalance b ON b.SiteCode=@SiteCode AND b.QrPayload=t.Qr
    LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode=@SiteCode AND pp.PartNo=b.PartNo AND pp.IsActive=1
    WHERE t.Qr<>N'';
    IF (SELECT COUNT(*) FROM #Out)<>(SELECT COUNT(*) FROM @Xml.nodes('/r/i') T(C) WHERE LTRIM(RTRIM(T.C.value('.','nvarchar(120)')))<>N'')
        THROW 61946,N'Có QR thùng không thuộc Site này hoặc không phải thùng thành phẩm.',1;
    DECLARE @DescCol sysname=NULL;
    IF OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NOT NULL
        SELECT TOP (1) @DescCol=c.name FROM sys.columns c WHERE c.object_id=OBJECT_ID(N'IFS.FVN_InventoryPart') AND c.name IN(N'Description',N'PartDescription',N'PartName')
        ORDER BY CASE c.name WHEN N'Description' THEN 0 WHEN N'PartDescription' THEN 1 ELSE 2 END;
    IF @DescCol IS NOT NULL
    BEGIN
        DECLARE @NameSql nvarchar(max)=N'UPDATE o SET ItemName=LEFT(ip.'+QUOTENAME(@DescCol)+N',200) FROM #Out o JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=@SiteCode AND ip.PartNo=o.ItemCode;';
        EXEC sys.sp_executesql @NameSql,N'@SiteCode nvarchar(30)',@SiteCode=@SiteCode;
    END;
    UPDATE #Out SET ItemName=ISNULL(NULLIF(LTRIM(RTRIM(ItemName)),N''),ItemCode);
    SELECT Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemName,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE FROM #Out ORDER BY Seq;
END;
GO

/* ==================== 5. Chứng từ ghép khi bấm IN ====================
   @Pairs: "MH|chuỗi LOT" ngăn bởi ';' đúng như danh sách "kiểm tra ghép LOT" (MH = FactoryPartNo hoặc CustomerPartNo, chuỗi = LOT-SL,LOT-SL). */
IF OBJECT_ID(N'MES.usp_FVN_Delivery_RecordFgLotCombine',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_RecordFgLotCombine AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_RecordFgLotCombine
    @DeliverySessionId uniqueidentifier,@Pairs nvarchar(max),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@Pairs)),N'') IS NULL OR @ActorCode IS NULL
        THROW 61947,N'Phiên giao, danh sách dòng ghép và người thao tác là bắt buộc.',1;

    DECLARE @Site nvarchar(30)=(SELECT SiteCode FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId);
    IF @Site IS NULL THROW 61948,N'Không tìm thấy phiên giao hàng.',1;

    CREATE TABLE #Pair(Mh nvarchar(100) NOT NULL,Chain nvarchar(1000) NOT NULL);
    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(@Pairs,N';',N'</i><i>')+N'</i></r>');
    INSERT #Pair(Mh,Chain)
    SELECT LTRIM(RTRIM(LEFT(v,CHARINDEX(N'|',v)-1))),LTRIM(RTRIM(SUBSTRING(v,CHARINDEX(N'|',v)+1,1000)))
    FROM (SELECT T.C.value('.','nvarchar(1200)') AS v FROM @Xml.nodes('/r/i') T(C)) q WHERE CHARINDEX(N'|',v)>1;
    IF NOT EXISTS(SELECT 1 FROM #Pair) THROW 61949,N'Danh sách dòng ghép không đúng định dạng MH|LOT-SL,LOT-SL.',1;

    /* Dòng giao có > 1 LOT (cùng điều kiện và chuỗi LOT như màn hình kiểm tra ghép). */
    CREATE TABLE #Lot(LineId bigint NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,
                      NeedQty decimal(19,6) NOT NULL,FreeQty decimal(19,6) NOT NULL,PRIMARY KEY(LineId,MaterialLotId));
    INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
    SELECT a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo,SUM(a.AllocatedQty),
           SUM(CASE WHEN s.HandlingUnitId IS NULL THEN a.AllocatedQty ELSE 0 END)
    FROM MES.FVN_DeliveryAllocation a
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
    LEFT JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
    WHERE a.DeliverySessionId=@DeliverySessionId AND a.AllocationStatus IN('ALLOCATED','POSTED')
    GROUP BY a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo;

    CREATE TABLE #Target(LineId bigint NOT NULL PRIMARY KEY,PartNo nvarchar(100) NOT NULL,Chain nvarchar(1000) NOT NULL);
    INSERT #Target(LineId,PartNo,Chain)
    SELECT l.DeliverySessionLineId,MAX(x.PartNo),
           STUFF((SELECT N','+y.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,ROUND(y.NeedQty,0))) FROM #Lot y WHERE y.LineId=l.DeliverySessionLineId
                  ORDER BY y.LotNo FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N'')
    FROM MES.FVN_DeliverySessionLine l JOIN #Lot x ON x.LineId=l.DeliverySessionLineId
    WHERE l.DeliverySessionId=@DeliverySessionId
    GROUP BY l.DeliverySessionLineId,ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo)
    HAVING COUNT(*)>1;
    DELETE t FROM #Target t WHERE NOT EXISTS(
        SELECT 1 FROM #Pair p JOIN MES.FVN_DeliverySessionLine l ON l.DeliverySessionLineId=t.LineId
        WHERE p.Mh=ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo) AND p.Chain=t.Chain);
    IF NOT EXISTS(SELECT 1 FROM #Target) THROW 61950,N'Các dòng đã chọn không còn khớp danh sách ghép của phiên (LOT đã đổi). Bấm KIỂM TRA GHÉP LOT lại.',1;

    CREATE TABLE #Result(FgLotCombineId bigint NOT NULL,DeliverySessionLineId bigint NOT NULL,CombineNo nvarchar(20) NOT NULL,QrPayload nvarchar(40) NOT NULL,
                         LotChain nvarchar(1000) NOT NULL,TotalQty decimal(19,6) NOT NULL,PackQty decimal(19,6) NULL,SplitCount int NOT NULL,IsReplay bit NOT NULL);
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @LineId bigint,@PartNo nvarchar(100),@Chain nvarchar(1000);
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT LineId,PartNo,Chain FROM #Target ORDER BY LineId;
        OPEN c; FETCH NEXT FROM c INTO @LineId,@PartNo,@Chain;
        WHILE @@FETCH_STATUS=0
        BEGIN
            DECLARE @Res nvarchar(255)=N'FVN_FGCOMBINE:'+CONVERT(nvarchar(20),@LineId),@Lk int;
            EXEC @Lk=sys.sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
            IF @Lk<0 THROW 61951,N'Không khóa được dòng giao để ghép, thử lại sau.',1;

            DECLARE @OldId bigint=NULL,@OldChain nvarchar(1000)=NULL;
            SELECT @OldId=FgLotCombineId,@OldChain=LotChain FROM MES.FVN_FgLotCombine WHERE DeliverySessionLineId=@LineId AND Status<>'VOID';
            IF @OldId IS NOT NULL AND @OldChain=@Chain
            BEGIN
                INSERT #Result SELECT g.FgLotCombineId,g.DeliverySessionLineId,g.CombineNo,g.QrPayload,g.LotChain,g.TotalQty,g.PackQty,0,1
                FROM MES.FVN_FgLotCombine g WHERE g.FgLotCombineId=@OldId;
                FETCH NEXT FROM c INTO @LineId,@PartNo,@Chain; CONTINUE;
            END;
            IF @OldId IS NOT NULL
            BEGIN
                IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE FgLotCombineId=@OldId AND Status='ISSUED')
                    THROW 61952,N'Tem ghép của dòng này đã dùng (ISSUED), không thay được.',1;
                UPDATE MES.FVN_FgLotCombine SET Status='VOID',ClosedAtUtc=SYSUTCDATETIME(),VoidReason=N'SUPERSEDED: chuỗi LOT của dòng giao đã đổi' WHERE FgLotCombineId=@OldId;
            END;

            INSERT MES.FVN_FgLotCombine(SiteCode,PartNo,DeliverySessionId,DeliverySessionLineId,TotalQty,LotCount,LotChain,PackQty,IdempotencyKey,CreatedBy)
            SELECT @Site,@PartNo,@DeliverySessionId,@LineId,SUM(NeedQty),COUNT(*),@Chain,
                   (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=@Site AND ic.Code=@PartNo),
                   N'FGC:'+CONVERT(nvarchar(36),NEWID()),@ActorCode
            FROM #Lot WHERE LineId=@LineId;
            DECLARE @CombineId bigint=SCOPE_IDENTITY(),@Seq int=0,@Splits int=0;

            /* (a) Thùng đã quét QR trong phiên: đưa vào chứng từ (đã claim bởi phiên này). */
            INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source)
            SELECT @CombineId,@Seq+ROW_NUMBER() OVER(ORDER BY s.HandlingUnitId),s.HandlingUnitId,a.MaterialLotId,SUM(a.AllocatedQty),'SCANNED'
            FROM MES.FVN_DeliveryAllocation a JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId AND s.HandlingUnitId IS NOT NULL
            WHERE a.DeliverySessionId=@DeliverySessionId AND a.DeliverySessionLineId=@LineId AND a.AllocationStatus IN('ALLOCATED','POSTED')
            GROUP BY s.HandlingUnitId,a.MaterialLotId;
            SET @Seq=(SELECT COUNT(*) FROM MES.FVN_FgLotCombineLine WHERE FgLotCombineId=@CombineId);

            /* (b) Phần quét kiểu cũ theo LOT: lấy thùng FG tự do theo FIFO, thùng cuối không vừa thì TÁCH THẬT. */
            DECLARE @LotId bigint,@Remain decimal(19,6),@LotNo nvarchar(120);
            DECLARE lc CURSOR LOCAL FAST_FORWARD FOR SELECT MaterialLotId,FreeQty,LotNo FROM #Lot WHERE LineId=@LineId AND FreeQty>0 ORDER BY LotNo;
            OPEN lc; FETCH NEXT FROM lc INTO @LotId,@Remain,@LotNo;
            WHILE @@FETCH_STATUS=0
            BEGIN
                DECLARE @LotRes nvarchar(255)=N'FVN_FGCOMBINE_LOT:'+CONVERT(nvarchar(20),@LotId),@Lk2 int;
                EXEC @Lk2=sys.sp_getapplock @Resource=@LotRes,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
                IF @Lk2<0 THROW 61951,N'Không khóa được LOT để chọn thùng ghép, thử lại sau.',1;
                WHILE @Remain>0
                BEGIN
                    DECLARE @HuId bigint=NULL,@Eff decimal(19,6)=NULL,@Qr nvarchar(120)=NULL,@NewHu bigint=NULL;
                    SELECT TOP (1) @HuId=b.HandlingUnitId,@Eff=b.EffectiveQty,@Qr=b.QrPayload
                    FROM MES.vw_FVN_FgCartonBalance b
                    WHERE b.SiteCode=@Site AND b.MaterialLotId=@LotId AND b.IsFree=1
                      AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y WHERE y.FgLotCombineId=@CombineId AND y.HandlingUnitId=b.HandlingUnitId)
                    ORDER BY b.HandlingUnitId;
                    IF @HuId IS NULL
                        THROW 61953,N'Không đủ thùng FG nguyên vẹn của LOT để ghép (phần còn lại chưa có thùng HU). Kiểm tra thùng đã tạo / đã nhận kho cho LOT này.',1;
                    IF @Eff<=@Remain
                    BEGIN
                        SET @Seq+=1;
                        INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@HuId,@LotId,@Eff,'FIFO_WHOLE');
                        SET @Remain-=@Eff;
                    END
                    ELSE
                    BEGIN
                        DECLARE @QtyList nvarchar(100)=CONVERT(nvarchar(30),CONVERT(bigint,@Eff-@Remain))+N';'+CONVERT(nvarchar(30),CONVERT(bigint,@Remain));
                        DECLARE @SplitKey nvarchar(170)=N'FGC:'+CONVERT(nvarchar(20),@CombineId)+N':'+CONVERT(nvarchar(20),@HuId);
                        EXEC MES.usp_FVN_FgHU_SplitMulti @SiteCode=@Site,@SourceQrPayload=@Qr,@QuantityList=@QtyList,
                             @Reason=N'Tách thùng để ghép LOT khi giao hàng',@ActorCode=@ActorCode,@IdempotencyKey=@SplitKey,
                             @FirstNewHuId=@NewHu OUTPUT,@ReturnResult=0;
                        SET @Seq+=1; SET @Splits+=1;
                        INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@NewHu,@LotId,@Remain,'FIFO_SPLIT');
                        SET @Remain=0;
                    END;
                END;
                FETCH NEXT FROM lc INTO @LotId,@Remain,@LotNo;
            END;
            CLOSE lc; DEALLOCATE lc;

            IF (SELECT SUM(Qty) FROM MES.FVN_FgLotCombineLine WHERE FgLotCombineId=@CombineId)<>(SELECT SUM(NeedQty) FROM #Lot WHERE LineId=@LineId)
                THROW 61954,N'Tổng SL các thùng trong chứng từ không bằng SL đã phân bổ của dòng giao.',1;
            INSERT #Result SELECT g.FgLotCombineId,g.DeliverySessionLineId,g.CombineNo,g.QrPayload,g.LotChain,g.TotalQty,g.PackQty,@Splits,0
            FROM MES.FVN_FgLotCombine g WHERE g.FgLotCombineId=@CombineId;
            FETCH NEXT FROM c INTO @LineId,@PartNo,@Chain;
        END;
        CLOSE c; DEALLOCATE c;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
    SELECT FgLotCombineId,DeliverySessionLineId,CombineNo,QrPayload,LotChain,TotalQty,PackQty,SplitCount,IsReplay,
           CASE WHEN PackQty>0 AND TotalQty>PackQty THEN 1 ELSE 0 END AS ExceedsPackQty
    FROM #Result ORDER BY DeliverySessionLineId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_Void',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotCombine_Void AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotCombine_Void @FgLotCombineId bigint,@Reason nvarchar(400),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 61955,N'Cần lý do hủy tem ghép.',1;
    UPDATE MES.FVN_FgLotCombine SET Status='VOID',ClosedAtUtc=SYSUTCDATETIME(),VoidReason=LEFT(@Reason+N' ('+@ActorCode+N')',400)
    WHERE FgLotCombineId=@FgLotCombineId AND Status='OPEN';
    IF @@ROWCOUNT<>1 THROW 61956,N'Chỉ hủy được tem ghép đang OPEN.',1;
END;
GO

/* ==================== 6. Vá quét giao: SL hiệu lực + chặn thùng đang trong chứng từ ghép ==================== */
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),
            @QtyOld nvarchar(100)=N'@ContainerPackedQty=c.PackedQty',
            @QtyNew nvarchar(600)=N'@ContainerPackedQty=c.PackedQty-ISNULL((SELECT SUM(ev.Quantity) FROM MES.FVN_HandlingUnitMaterialEvent ev WHERE ev.HandlingUnitId=h.HandlingUnitId AND ev.EventType IN(''SPLIT_OUT'',''MERGE_OUT'')),0)',
            @Anchor nvarchar(300)=N'THROW 58345,N''Handling unit PartNo does not match the selected delivery order line.'',1;',
            @Guard nvarchar(900)=N'
        /* 290: thùng đã đưa vào tem ghép LOT chưa dùng không được quét giao riêng lẻ. */
        IF @HandlingUnitId IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y2 JOIN MES.FVN_FgLotCombine g2 ON g2.FgLotCombineId=y2.FgLotCombineId AND g2.Status=''OPEN'' WHERE y2.HandlingUnitId=@HandlingUnitId AND g2.DeliverySessionId<>@DeliverySessionId)
            THROW 61957,N''Thùng đang nằm trong tem ghép LOT của phiên khác. Hủy tem ghép trước khi quét giao riêng.'',1;';
    IF @Def IS NULL OR CHARINDEX(N'290: thùng đã đưa vào tem ghép',@Def)>0 THROW 61958,N'Không đọc được định nghĩa hoặc đã vá 290.',1;
    IF CHARINDEX(@QtyOld,@Def)=0 OR CHARINDEX(@Anchor,@Def)=0 THROW 61959,N'Không tìm thấy điểm neo trong usp_FVN_Delivery_ScanAndAllocate để vá 290.',1;
    SET @Def=REPLACE(@Def,@QtyOld,@QtyNew);
    SET @Def=REPLACE(@Def,@Anchor,@Anchor+@Guard);
    DECLARE @Hdr_Def int=PATINDEX(N'%CREATE%PROC%%',LEFT(@Def,400));
    IF @Hdr_Def>0 SET @Def=STUFF(@Def,@Hdr_Def,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%PROC%%',LEFT(@Def,400))=0 THROW 61963,N'Không xác định được CREATE/ALTER PROCEDURE của định nghĩa cần vá.',1;
    EXEC sys.sp_executesql @Def;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* ==================== 7. Khi allocation của dòng giao POSTED: chứng từ ISSUED, thùng SHIPPED ==================== */
IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue;
GO
CREATE TRIGGER MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue ON MES.FVN_DeliveryAllocation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM inserted WHERE AllocationStatus='POSTED') RETURN;
    DECLARE @Done TABLE(FgLotCombineId bigint PRIMARY KEY);
    INSERT @Done
    SELECT g.FgLotCombineId FROM MES.FVN_FgLotCombine g
    WHERE g.Status='OPEN' AND EXISTS(SELECT 1 FROM inserted i WHERE i.DeliverySessionId=g.DeliverySessionId AND i.DeliverySessionLineId=g.DeliverySessionLineId AND i.AllocationStatus='POSTED')
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliverySessionId=g.DeliverySessionId AND a.DeliverySessionLineId=g.DeliverySessionLineId
                     AND a.AllocationStatus='ALLOCATED');
    UPDATE g SET Status='ISSUED',ClosedAtUtc=SYSUTCDATETIME() FROM MES.FVN_FgLotCombine g JOIN @Done d ON d.FgLotCombineId=g.FgLotCombineId;
    UPDATE h SET HandlingUnitStatus='SHIPPED',ShippedAtUtc=SYSUTCDATETIME()
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_FgLotCombineLine y ON y.HandlingUnitId=h.HandlingUnitId
    JOIN @Done d ON d.FgLotCombineId=y.FgLotCombineId
    WHERE h.HandlingUnitStatus='SEALED';
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('290',N'FG carton real split + FG lot combine voucher (carton level; no pallet split/merge)');
GO
