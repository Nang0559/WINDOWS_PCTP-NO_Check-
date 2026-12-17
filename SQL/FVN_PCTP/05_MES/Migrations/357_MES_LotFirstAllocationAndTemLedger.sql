/* 357 - Quản lý theo LOT, tem là sổ phát hành. Áp dụng cho LINH KIỆN (COMPONENT) và THÀNH PHẨM (FG).
   1. MES.FVN_LotPlan / FVN_LotPlanLine / FVN_LotPlanScan: kế hoạch cấp phát theo LOT (FIFO) lập từ nhu cầu, KHÔNG chỉ định thùng.
      Nguồn nhu cầu: ORDER (đơn hàng), PRODUCTION_REQUEST (yêu cầu từ sản xuất), COMPONENT_SALE (bán linh kiện thẳng), MANUAL.
   2. usp_FVN_LotPlan_Create: tính FIFO theo LOT, lấy LOT cũ trước; LOT chưa đủ thì lấy thêm LOT kế (=> kế hoạch nhiều LOT = sẽ có tem ghép).
   3. usp_FVN_LotPlan_CheckScan: người soạn hàng lấy thùng BẤT KỲ của LOT đang đến lượt FIFO và quét tem. Trả quyết định:
        OK          - thùng nguyên được dùng hết;
        NEED_SPLIT  - thùng lớn hơn phần cần: QUY TẮC CHẶT = phải tách, phần dư in tem mới (HU mới, STT kế tiếp). KHÔNG ghi nhận gì.
        REJECT      - sai LOT / sai thứ tự FIFO / tem đã dùng / thùng không rảnh.
   4. usp_FVN_LotPlan_RecordScan: ghi nhận thùng (nguyên) vào kế hoạch sau khi CheckScan = OK (hoặc sau khi tách xong, quét tem mới).
   5. usp_FVN_LotPlan_Complete / _Link: kế hoạch đủ SL => trả danh sách thùng nguồn; sau khi chứng từ MERGE ghi sổ => gắn QR/mã lô ghép vào kế hoạch.
   6. MES.vw_FVN_LotTemLedger: sổ phát hành tem theo LOT (đã phát / đang hiệu lực / đã thay thế / chờ in / SL trên tem đang hiệu lực / SL đang giữ trong kế hoạch).
   Không đổi tồn kho, không đổi tem đã phát, không đổi thủ tục cũ. Tách/ghép thực tế vẫn đi chứng từ HU (usp_FVN_HandlingUnitOperation_*).
   Cần 349, 350, 355. Ghép khác LOT cần MULTILOT_HU_MODE=ALLOW (linh kiện) hoặc ALLOW/ALLOW_FG (thành phẩm); kế hoạch báo rõ nếu chưa bật.
   SQL Server 2016 RTM. THROW 65700-65729. CHƯA chạy thử trên SQL Server. Rollback: Rollback/357_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65700,N'Migration 357 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350') OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='355')
    THROW 65701,N'Cần migration 350 và 355 trước 357.',1;
IF OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NULL OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NULL
   OR OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_ComponentLotFifoDate') IS NULL
    THROW 65702,N'Thiếu view tồn thùng hoặc hàm FIFO (290/241/242).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='357') THROW 65703,N'357 đã được ghi nhận.',1;
GO
IF OBJECT_ID(N'MES.FVN_LotPlan',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_LotPlan
    (
        LotPlanId      bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotPlan PRIMARY KEY,
        SiteCode       nvarchar(30)  NOT NULL,
        Kind           varchar(12)   NOT NULL,   -- COMPONENT | FG
        PartNo         nvarchar(100) NOT NULL,
        DemandSource   varchar(24)   NOT NULL,   -- ORDER | PRODUCTION_REQUEST | COMPONENT_SALE | MANUAL
        DemandRef      nvarchar(120) NULL,
        RequiredQty    decimal(19,6) NOT NULL,
        PackQty        decimal(19,6) NULL,       -- quy cách đóng gói (NULL = không xét)
        PlannedQty     decimal(19,6) NOT NULL,
        ShortageQty    decimal(19,6) NOT NULL,
        LotCount       int           NOT NULL,
        PlanStatus     varchar(12)   NOT NULL CONSTRAINT DF_FVN_LotPlan_Status DEFAULT('PLANNED'),
        MergedLotCode  nvarchar(120) NULL,       -- gắn sau khi chứng từ MERGE ghi sổ
        ResultQr       nvarchar(120) NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        CreatedBy      nvarchar(128) NOT NULL,
        CreatedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_FVN_LotPlan_At DEFAULT SYSUTCDATETIME(),
        ClosedAtUtc    datetime2(3)  NULL,
        CONSTRAINT UQ_FVN_LotPlan_Idem UNIQUE(IdempotencyKey),
        CONSTRAINT CK_FVN_LotPlan_Kind CHECK(Kind IN('COMPONENT','FG')),
        CONSTRAINT CK_FVN_LotPlan_Source CHECK(DemandSource IN('ORDER','PRODUCTION_REQUEST','COMPONENT_SALE','MANUAL')),
        CONSTRAINT CK_FVN_LotPlan_Status CHECK(PlanStatus IN('PLANNED','COMPLETE','LINKED','CANCELLED')),
        CONSTRAINT CK_FVN_LotPlan_Qty CHECK(RequiredQty>0 AND PlannedQty>=0 AND ShortageQty>=0),
        CONSTRAINT FK_FVN_LotPlan_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
    CREATE TABLE MES.FVN_LotPlanLine
    (
        LotPlanId      bigint        NOT NULL,
        LineSeq        int           NOT NULL,      -- thứ tự FIFO (1 = lấy trước)
        MaterialLotId  bigint        NOT NULL,
        LotNo          nvarchar(120) NOT NULL,
        PlanQty        decimal(19,6) NOT NULL,
        ConfirmedQty   decimal(19,6) NOT NULL CONSTRAINT DF_FVN_LotPlanLine_Conf DEFAULT(0),
        CONSTRAINT PK_FVN_LotPlanLine PRIMARY KEY(LotPlanId,LineSeq),
        CONSTRAINT UQ_FVN_LotPlanLine_Lot UNIQUE(LotPlanId,MaterialLotId),
        CONSTRAINT CK_FVN_LotPlanLine_Qty CHECK(PlanQty>0 AND ConfirmedQty>=0 AND ConfirmedQty<=PlanQty),
        CONSTRAINT FK_FVN_LotPlanLine_Plan FOREIGN KEY(LotPlanId) REFERENCES MES.FVN_LotPlan(LotPlanId),
        CONSTRAINT FK_FVN_LotPlanLine_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId)
    );
    CREATE TABLE MES.FVN_LotPlanScan
    (
        LotPlanScanId  bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotPlanScan PRIMARY KEY,
        LotPlanId      bigint        NOT NULL,
        LineSeq        int           NOT NULL,
        HandlingUnitId bigint        NOT NULL,
        QrPayload      nvarchar(120) NOT NULL,
        Quantity       decimal(19,6) NOT NULL,
        ScannedBy      nvarchar(128) NOT NULL,
        ScannedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_FVN_LotPlanScan_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT UQ_FVN_LotPlanScan_HU UNIQUE(LotPlanId,HandlingUnitId),     -- một tem chỉ vào một kế hoạch một lần
        CONSTRAINT CK_FVN_LotPlanScan_Qty CHECK(Quantity>0),
        CONSTRAINT FK_FVN_LotPlanScan_Line FOREIGN KEY(LotPlanId,LineSeq) REFERENCES MES.FVN_LotPlanLine(LotPlanId,LineSeq),
        CONSTRAINT FK_FVN_LotPlanScan_HU FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId)
    );
    CREATE INDEX IX_FVN_LotPlanScan_HU ON MES.FVN_LotPlanScan(HandlingUnitId);
END
GO
/* ---- Thùng đang rảnh theo loại, một dòng / thùng / LOT: dùng chung cho Create và CheckScan ---- */
IF OBJECT_ID(N'MES.vw_FVN_LotPlanFreeHu',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotPlanFreeHu;
GO
CREATE VIEW MES.vw_FVN_LotPlanFreeHu
AS
SELECT CONVERT(varchar(12),'FG') AS Kind,b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.InternalLotNo AS LotNo,
       b.EffectiveQty AS AvailQty,b.MinCloseQty AS PackQty,
       MES.ufn_FVN_FgLotFifoKey(b.InternalLotNo) AS FifoKey,
       CONVERT(date,h.CreatedAtUtc) AS FifoDate,h.CreatedAtUtc
FROM MES.vw_FVN_FgCartonBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.IsFree=1 AND b.EffectiveQty>0
UNION ALL
SELECT 'COMPONENT',b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.LotNo,
       b.PartNotIssuedQty,CONVERT(decimal(19,6),NULL),
       CONVERT(nvarchar(40),CONVERT(char(8),MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),112)+b.LotNo),
       MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),h.CreatedAtUtc
FROM MES.vw_FVN_HandlingUnitWipBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.CartonMaterialState IN('NOT_ISSUED','PART_AVAILABLE') AND b.PartNotIssuedQty>0
  AND h.HandlingUnitStatus NOT IN('OPEN','VOID','SHIPPED','RETIRED');
GO
/* ---- 2. Lập kế hoạch FIFO theo LOT ---- */
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_Create',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Create
    @SiteCode nvarchar(30), @Kind varchar(12), @PartNo nvarchar(100), @RequiredQty decimal(19,6),
    @DemandSource varchar(24), @DemandRef nvarchar(120)=NULL, @PackQty decimal(19,6)=NULL,
    @ActorCode nvarchar(128), @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
    IF @SiteCode=N'' OR @PartNo=N'' OR ISNULL(@RequiredQty,0)<=0 THROW 65710,N'Thiếu Site / PartNo hoặc SL yêu cầu <= 0.',1;
    IF @Kind NOT IN('COMPONENT','FG') THROW 65711,N'Kind phải là COMPONENT hoặc FG.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL THROW 65712,N'Thiếu ActorCode / IdempotencyKey.',1;

    DECLARE @Existing bigint=(SELECT LotPlanId FROM MES.FVN_LotPlan WHERE IdempotencyKey=@IdempotencyKey);
    IF @Existing IS NULL
    BEGIN
        DECLARE @Lot TABLE(Seq int IDENTITY(1,1) PRIMARY KEY,MaterialLotId bigint,LotNo nvarchar(120),AvailQty decimal(19,6),PlanQty decimal(19,6));
        /* Tồn rảnh gộp theo LOT, trừ phần các kế hoạch khác đang giữ (chưa hủy) để không cấp trùng. */
        INSERT @Lot(MaterialLotId,LotNo,AvailQty,PlanQty)
        SELECT g.MaterialLotId,g.LotNo,g.AvailQty,0
        FROM (SELECT f.MaterialLotId,f.LotNo,MIN(f.FifoKey) AS FifoKey,MIN(f.CreatedAtUtc) AS FirstAt,
                     SUM(f.AvailQty)-ISNULL(MAX(h.HeldQty),0) AS AvailQty
              FROM MES.vw_FVN_LotPlanFreeHu f
              OUTER APPLY (SELECT SUM(l.PlanQty-l.ConfirmedQty) AS HeldQty FROM MES.FVN_LotPlanLine l JOIN MES.FVN_LotPlan p ON p.LotPlanId=l.LotPlanId
                           WHERE l.MaterialLotId=f.MaterialLotId AND p.PlanStatus IN('PLANNED','COMPLETE')) h
              WHERE f.Kind=@Kind AND f.SiteCode=@SiteCode AND f.PartNo=@PartNo
              GROUP BY f.MaterialLotId,f.LotNo) g
        WHERE g.AvailQty>0
        ORDER BY g.FifoKey,g.FirstAt,g.LotNo;

        DECLARE @Left decimal(19,6)=@RequiredQty,@Seq int=1,@Max int=(SELECT COUNT(*) FROM @Lot),@Take decimal(19,6),@Av decimal(19,6);
        WHILE @Seq<=@Max AND @Left>0
        BEGIN
            SELECT @Av=AvailQty FROM @Lot WHERE Seq=@Seq;
            SET @Take=CASE WHEN @Av<@Left THEN @Av ELSE @Left END;
            UPDATE @Lot SET PlanQty=@Take WHERE Seq=@Seq;
            SET @Left-=@Take; SET @Seq+=1;
        END;

        BEGIN TRANSACTION;
        INSERT MES.FVN_LotPlan(SiteCode,Kind,PartNo,DemandSource,DemandRef,RequiredQty,PackQty,PlannedQty,ShortageQty,LotCount,IdempotencyKey,CreatedBy)
        SELECT @SiteCode,@Kind,@PartNo,@DemandSource,@DemandRef,@RequiredQty,@PackQty,@RequiredQty-@Left,@Left,
               (SELECT COUNT(*) FROM @Lot WHERE PlanQty>0),@IdempotencyKey,@ActorCode;
        SET @Existing=SCOPE_IDENTITY();
        INSERT MES.FVN_LotPlanLine(LotPlanId,LineSeq,MaterialLotId,LotNo,PlanQty)
        SELECT @Existing,ROW_NUMBER() OVER(ORDER BY Seq),MaterialLotId,LotNo,PlanQty FROM @Lot WHERE PlanQty>0;
        COMMIT;
    END;

    SELECT p.LotPlanId,p.Kind,p.PartNo,p.RequiredQty,p.PlannedQty,p.ShortageQty,p.LotCount,p.PlanStatus,
           CONVERT(bit,CASE WHEN p.LotCount>1 THEN 1 ELSE 0 END) AS NeedsMerge,p.PackQty,
           l.LineSeq,l.LotNo,l.PlanQty,l.ConfirmedQty
    FROM MES.FVN_LotPlan p LEFT JOIN MES.FVN_LotPlanLine l ON l.LotPlanId=p.LotPlanId
    WHERE p.LotPlanId=@Existing ORDER BY l.LineSeq;
END;
GO
/* ---- 3. Kiểm tra thùng được quét (chưa ghi) ---- */
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_CheckScan',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_CheckScan AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_CheckScan @LotPlanId bigint, @QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30),@Kind varchar(12),@Part nvarchar(100),@Status varchar(12);
    SELECT @Site=SiteCode,@Kind=Kind,@Part=PartNo,@Status=PlanStatus FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
    IF @Site IS NULL THROW 65715,N'Không tìm thấy kế hoạch.',1;
    SET @QrPayload=LTRIM(RTRIM(ISNULL(@QrPayload,N'')));

    DECLARE @Hu bigint,@Lot bigint,@Avail decimal(19,6),@Msg nvarchar(300)=NULL,@Seq int,@Need decimal(19,6),@Decision varchar(12);
    SELECT TOP(1) @Hu=HandlingUnitId,@Lot=MaterialLotId,@Avail=AvailQty FROM MES.vw_FVN_LotPlanFreeHu
    WHERE Kind=@Kind AND SiteCode=@Site AND QrPayload=@QrPayload;

    IF @Status<>'PLANNED' SET @Msg=N'Kế hoạch không còn ở trạng thái PLANNED.';
    ELSE IF @Hu IS NULL SET @Msg=N'Tem không tồn tại, không rảnh (đã dùng/khóa/đã thay thế) hoặc sai loại hàng. Nếu là tem đã RETIRED, quét tem mới thay thế.';
    ELSE IF EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan WHERE LotPlanId=@LotPlanId AND HandlingUnitId=@Hu) SET @Msg=N'Tem đã được quét vào kế hoạch này.';
    ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@Hu AND c.PartNo=@Part) SET @Msg=N'Sai mã hàng.';
    ELSE
    BEGIN
        SELECT TOP(1) @Seq=l.LineSeq,@Need=l.PlanQty-l.ConfirmedQty FROM MES.FVN_LotPlanLine l
        WHERE l.LotPlanId=@LotPlanId AND l.MaterialLotId=@Lot;
        IF @Seq IS NULL SET @Msg=N'LOT của thùng này không nằm trong kế hoạch.';
        ELSE IF @Need<=0 SET @Msg=N'LOT này đã đủ số lượng theo kế hoạch.';
        ELSE IF EXISTS(SELECT 1 FROM MES.FVN_LotPlanLine e WHERE e.LotPlanId=@LotPlanId AND e.LineSeq<@Seq AND e.ConfirmedQty<e.PlanQty)
            SET @Msg=N'Sai thứ tự FIFO: còn LOT cũ hơn trong kế hoạch chưa đủ. Lấy LOT '+(SELECT TOP(1) e.LotNo FROM MES.FVN_LotPlanLine e WHERE e.LotPlanId=@LotPlanId AND e.LineSeq<@Seq AND e.ConfirmedQty<e.PlanQty ORDER BY e.LineSeq)+N' trước.';
    END;

    IF @Msg IS NOT NULL SET @Decision='REJECT';
    ELSE IF @Avail<=@Need SET @Decision='OK';
    ELSE SET @Decision='NEED_SPLIT';   /* QUY TẮC CHẶT: thùng lớn hơn phần cần => tách, phần dư in tem mới */

    SELECT @Decision AS Decision,@Msg AS Reason,@Hu AS HandlingUnitId,@Seq AS LineSeq,@Avail AS AvailQty,@Need AS NeedQty,
           CASE WHEN @Decision='NEED_SPLIT' THEN @Need END AS TakeQty,
           CASE WHEN @Decision='NEED_SPLIT' THEN @Avail-@Need END AS RemainderQty;
END;
GO
/* ---- 4. Ghi nhận thùng NGUYÊN vào kế hoạch (CheckScan phải trả OK) ---- */
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_RecordScan',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_RecordScan AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_RecordScan @LotPlanId bigint, @QrPayload nvarchar(120), @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @chk TABLE(Decision varchar(12),Reason nvarchar(300),HandlingUnitId bigint,LineSeq int,AvailQty decimal(19,6),NeedQty decimal(19,6),TakeQty decimal(19,6),RemainderQty decimal(19,6));
    BEGIN TRANSACTION;
    SELECT 1 FROM MES.FVN_LotPlan WITH(UPDLOCK,HOLDLOCK) WHERE LotPlanId=@LotPlanId;
    INSERT @chk EXEC MES.usp_FVN_LotPlan_CheckScan @LotPlanId=@LotPlanId,@QrPayload=@QrPayload;
    DECLARE @d varchar(12),@r nvarchar(300),@hu bigint,@seq int,@q decimal(19,6);
    SELECT @d=Decision,@r=Reason,@hu=HandlingUnitId,@seq=LineSeq,@q=AvailQty FROM @chk;
    IF @d='NEED_SPLIT' THROW 65716,N'Thùng lớn hơn phần cần: phải tách (phần dư in tem mới) rồi quét tem mới.',1;
    IF @d<>'OK' THROW 65717,@r,1;
    INSERT MES.FVN_LotPlanScan(LotPlanId,LineSeq,HandlingUnitId,QrPayload,Quantity,ScannedBy) VALUES(@LotPlanId,@seq,@hu,LTRIM(RTRIM(@QrPayload)),@q,@ActorCode);
    UPDATE MES.FVN_LotPlanLine SET ConfirmedQty=ConfirmedQty+@q WHERE LotPlanId=@LotPlanId AND LineSeq=@seq;
    COMMIT;
    SELECT @LotPlanId AS LotPlanId,@seq AS LineSeq,@q AS Quantity,
           (SELECT COUNT(*) FROM MES.FVN_LotPlanLine WHERE LotPlanId=@LotPlanId AND ConfirmedQty<PlanQty) AS LinesStillOpen;
END;
GO
/* ---- 5. Hoàn tất kế hoạch (đủ SL) => danh sách thùng nguồn; Link => gắn kết quả ---- */
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_Complete',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_Complete AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Complete @LotPlanId bigint
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRANSACTION;
    DECLARE @st varchar(12)=(SELECT PlanStatus FROM MES.FVN_LotPlan WITH(UPDLOCK,HOLDLOCK) WHERE LotPlanId=@LotPlanId);
    IF @st IS NULL THROW 65718,N'Không tìm thấy kế hoạch.',1;
    IF @st NOT IN('PLANNED','COMPLETE') THROW 65719,N'Kế hoạch không ở trạng thái PLANNED/COMPLETE.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_LotPlanLine WHERE LotPlanId=@LotPlanId AND ConfirmedQty<PlanQty) THROW 65720,N'Kế hoạch chưa quét đủ số lượng.',1;
    IF (SELECT ShortageQty FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId)>0 THROW 65721,N'Kế hoạch còn THIẾU tồn; không hoàn tất được.',1;
    UPDATE MES.FVN_LotPlan SET PlanStatus='COMPLETE' WHERE LotPlanId=@LotPlanId;
    COMMIT;
    SELECT s.LineSeq,s.QrPayload,s.Quantity,l.LotNo FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlanLine l ON l.LotPlanId=s.LotPlanId AND l.LineSeq=s.LineSeq
    WHERE s.LotPlanId=@LotPlanId ORDER BY s.LineSeq,s.LotPlanScanId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_Link',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_Link AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Link @LotPlanId bigint, @ResultQr nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @merged nvarchar(120)=(SELECT MergedLotCode FROM MES.FVN_HandlingUnit WHERE QrPayload=LTRIM(RTRIM(@ResultQr)));
    UPDATE MES.FVN_LotPlan SET PlanStatus='LINKED',ResultQr=LTRIM(RTRIM(@ResultQr)),MergedLotCode=@merged,ClosedAtUtc=SYSUTCDATETIME()
    WHERE LotPlanId=@LotPlanId AND PlanStatus='COMPLETE';
    IF @@ROWCOUNT<>1 THROW 65722,N'Chỉ gắn kết quả cho kế hoạch đã COMPLETE.',1;
    SELECT LotPlanId,PlanStatus,ResultQr,MergedLotCode FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_Cancel',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Cancel @LotPlanId bigint
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE MES.FVN_LotPlan SET PlanStatus='CANCELLED',ClosedAtUtc=SYSUTCDATETIME() WHERE LotPlanId=@LotPlanId AND PlanStatus IN('PLANNED','COMPLETE');
    IF @@ROWCOUNT<>1 THROW 65723,N'Không hủy được: kế hoạch không ở PLANNED/COMPLETE.',1;
END;
GO
/* ---- 6. Sổ phát hành tem theo LOT ---- */
IF OBJECT_ID(N'MES.vw_FVN_LotTemLedger',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotTemLedger;
GO
CREATE VIEW MES.vw_FVN_LotTemLedger
AS
SELECT h.SiteCode,c.PartNo,ml.LotNo,
       COUNT(DISTINCT h.HandlingUnitId) AS TemIssued,
       COUNT(DISTINCT CASE WHEN h.HandlingUnitStatus NOT IN('VOID','SHIPPED','RETIRED') THEN h.HandlingUnitId END) AS TemActive,
       COUNT(DISTINCT CASE WHEN h.HandlingUnitStatus='RETIRED' THEN h.HandlingUnitId END) AS TemRetired,
       COUNT(DISTINCT CASE WHEN h.HandlingUnitStatus='VOID' THEN h.HandlingUnitId END) AS TemVoid,
       ISNULL(SUM(CASE WHEN h.HandlingUnitStatus NOT IN('VOID','SHIPPED','RETIRED') THEN c.PackedQty END),0) AS ActiveTemQty,
       COUNT(DISTINCT CASE WHEN h.MergedLotCode IS NOT NULL THEN h.HandlingUnitId END) AS TemMergedKind,
       ISNULL(MAX(p.HeldQty),0) AS PlanHeldQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY (SELECT SUM(l.PlanQty-l.ConfirmedQty) AS HeldQty FROM MES.FVN_LotPlanLine l JOIN MES.FVN_LotPlan lp ON lp.LotPlanId=l.LotPlanId
             WHERE l.MaterialLotId=c.MaterialLotId AND lp.PlanStatus IN('PLANNED','COMPLETE')) p
GROUP BY h.SiteCode,c.PartNo,ml.LotNo;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_Create     TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_CheckScan  TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_RecordScan TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_Complete   TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_Link       TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_Cancel     TO MES_Operator;
    GRANT SELECT ON OBJECT::MES.vw_FVN_LotTemLedger         TO MES_Operator;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='357')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('357',N'LOT-first allocation plan (FIFO) + tem issuance ledger, strict remainder rule');
GO
