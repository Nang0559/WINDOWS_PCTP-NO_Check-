/*
 Migration 291: bổ sung cho 290 (tách thùng thật + chứng từ ghép LOT thành phẩm).
 Chạy sau 290. SQL Server 2016. Chưa chạy trên SQL Server trong phiên soạn thảo. Rollback: Rollback/291_ROLLBACK.sql.

 1. usp_FVN_FgCombine_Targets / _Pick: một nơi duy nhất quyết định dòng nào cần ghép và lấy thùng nào (dùng chung cho kế hoạch và ghi nhận).
    Thùng LẺ (< MinCloseQty) được lấy trước để không tạo thêm thùng lẻ; thùng cuối không vừa thì tách thật.
 2. usp_FVN_Delivery_FgCombinePlan: kế hoạch ghép theo dòng (Cần / Đủ / Thiếu / số thùng dự kiến tách) cho lưới "Kiểm tra ghép LOT".
 3. usp_FVN_Delivery_RecordFgLotCombine (thay 290): dòng thiếu thùng HU KHÔNG ném lỗi nữa. Dòng đủ vẫn được ghi nhận và in;
    dòng thiếu trả ResultStatus='SHORT' kèm ShortQty / ShortDetail. Hàng tồn cũ chưa có thùng HU: kho tạo thùng trước (đã chốt).
 4. usp_FVN_FgLotCombine_CartonQrs: QR các thùng cần dán tem lại sau khi tách (thùng mới + thùng gốc đã đổi SL).
 5. usp_FVN_FgLotCombine_MarkPrinted: ghi nhận tem ghép đã in. usp_FVN_FgLotCombine_ReleaseSession: hủy chứng từ OPEN của một phiên (giải phóng thùng).
 THROW 61970-61989.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61970,N'Migration 291 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='290') THROW 61971,N'Phải chạy migration 290 trước 291.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291') THROW 61972,N'Migration 291 đã được ghi nhận. Không chạy lại.',1;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintedAtUtc') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD PrintedAtUtc datetime2(3) NULL, PrintedBy nvarchar(128) NULL,
        PrintCount int NOT NULL CONSTRAINT DF_FVN_FgLotCombine_PrintCount DEFAULT(0);
GO

/* ==================== 1. Dòng cần ghép của phiên (caller tạo #Lot, #Target) ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgCombine_Targets',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgCombine_Targets AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgCombine_Targets @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    /* Người gọi tạo trước:
       #Lot(LineId bigint,PartNo nvarchar(100),MaterialLotId bigint,LotNo nvarchar(120),NeedQty decimal(19,6),FreeQty decimal(19,6), PRIMARY KEY(LineId,MaterialLotId))
       #Target(LineId bigint PRIMARY KEY,PartNo nvarchar(100),Mh nvarchar(100),Chain nvarchar(1000)) */
    INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
    SELECT a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo,SUM(a.AllocatedQty),
           SUM(CASE WHEN s.HandlingUnitId IS NULL THEN a.AllocatedQty ELSE 0 END)
    FROM MES.FVN_DeliveryAllocation a
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
    LEFT JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
    WHERE a.DeliverySessionId=@DeliverySessionId AND a.AllocationStatus IN('ALLOCATED','POSTED')
    GROUP BY a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo;

    INSERT #Target(LineId,PartNo,Mh,Chain)
    SELECT l.DeliverySessionLineId,MAX(x.PartNo),ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo),
           STUFF((SELECT N','+y.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,ROUND(y.NeedQty,0))) FROM #Lot y WHERE y.LineId=l.DeliverySessionLineId
                  ORDER BY y.LotNo FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N'')
    FROM MES.FVN_DeliverySessionLine l JOIN #Lot x ON x.LineId=l.DeliverySessionLineId
    WHERE l.DeliverySessionId=@DeliverySessionId
    GROUP BY l.DeliverySessionLineId,ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo)
    HAVING COUNT(*)>1;
END;
GO

/* ==================== 2. Chọn thùng cho một LOT (caller tạo #Pick) ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgCombine_Pick',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgCombine_Pick AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgCombine_Pick @Site nvarchar(30),@LineId bigint,@LotId bigint,@Need decimal(19,6)
AS
BEGIN
    SET NOCOUNT ON;
    /* #Pick(LineId bigint,MaterialLotId bigint,Seq int,HandlingUnitId bigint NULL,QrPayload nvarchar(120) NULL,
             Eff decimal(19,6),TakeQty decimal(19,6),Action varchar(5))   Action: WHOLE | SPLIT | SHORT */
    DECLARE @Remain decimal(19,6)=@Need,@Seq int=0,@Hu bigint,@Qr nvarchar(120),@Eff decimal(19,6);
    DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
        SELECT b.HandlingUnitId,b.QrPayload,b.EffectiveQty
        FROM MES.vw_FVN_FgCartonBalance b
        WHERE b.SiteCode=@Site AND b.MaterialLotId=@LotId
          AND (b.IsFree=1
               OR (b.HandlingUnitStatus='SEALED' AND b.EffectiveQty>0   /* thùng đang giữ bởi chứng từ OPEN của CHÍNH dòng này: được tính là còn dùng được */
                   AND EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y JOIN MES.FVN_FgLotCombine g ON g.FgLotCombineId=y.FgLotCombineId
                              WHERE y.HandlingUnitId=b.HandlingUnitId AND g.Status='OPEN' AND g.DeliverySessionLineId=@LineId)
                   AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y JOIN MES.FVN_FgLotCombine g ON g.FgLotCombineId=y.FgLotCombineId
                                  WHERE y.HandlingUnitId=b.HandlingUnitId AND g.Status='OPEN' AND g.DeliverySessionLineId<>@LineId)
                   AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=b.HandlingUnitId AND k.ClaimStatus<>'RELEASED')
                   AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.HandlingUnitId=b.HandlingUnitId AND ct.ReceivedQty<ct.PlannedQty)))
        ORDER BY CASE WHEN b.IsPartial=1 THEN 0 ELSE 1 END,b.HandlingUnitId;
    OPEN pc; FETCH NEXT FROM pc INTO @Hu,@Qr,@Eff;
    WHILE @@FETCH_STATUS=0 AND @Remain>0
    BEGIN
        SET @Seq+=1;
        IF @Eff<=@Remain
        BEGIN
            INSERT #Pick(LineId,MaterialLotId,Seq,HandlingUnitId,QrPayload,Eff,TakeQty,Action) VALUES(@LineId,@LotId,@Seq,@Hu,@Qr,@Eff,@Eff,'WHOLE');
            SET @Remain-=@Eff;
        END
        ELSE
        BEGIN
            INSERT #Pick(LineId,MaterialLotId,Seq,HandlingUnitId,QrPayload,Eff,TakeQty,Action) VALUES(@LineId,@LotId,@Seq,@Hu,@Qr,@Eff,@Remain,'SPLIT');
            SET @Remain=0;
        END;
        FETCH NEXT FROM pc INTO @Hu,@Qr,@Eff;
    END;
    CLOSE pc; DEALLOCATE pc;
    IF @Remain>0
        INSERT #Pick(LineId,MaterialLotId,Seq,HandlingUnitId,QrPayload,Eff,TakeQty,Action) VALUES(@LineId,@LotId,@Seq+1,NULL,NULL,0,@Remain,'SHORT');
END;
GO

/* ==================== 3. Kế hoạch ghép cho lưới "Kiểm tra ghép LOT" ==================== */
IF OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePlan',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_FgCombinePlan AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_FgCombinePlan @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30)=(SELECT SiteCode FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId);
    IF @Site IS NULL THROW 61973,N'Không tìm thấy phiên giao hàng.',1;

    CREATE TABLE #Lot(LineId bigint NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,
                      NeedQty decimal(19,6) NOT NULL,FreeQty decimal(19,6) NOT NULL,PRIMARY KEY(LineId,MaterialLotId));
    CREATE TABLE #Target(LineId bigint NOT NULL PRIMARY KEY,PartNo nvarchar(100) NOT NULL,Mh nvarchar(100) NOT NULL,Chain nvarchar(1000) NOT NULL);
    CREATE TABLE #Pick(LineId bigint NOT NULL,MaterialLotId bigint NOT NULL,Seq int NOT NULL,HandlingUnitId bigint NULL,QrPayload nvarchar(120) NULL,
                       Eff decimal(19,6) NOT NULL,TakeQty decimal(19,6) NOT NULL,Action varchar(5) NOT NULL);
    EXEC MES.usp_FVN_FgCombine_Targets @DeliverySessionId=@DeliverySessionId;

    DECLARE @LineId bigint,@LotId bigint,@Free decimal(19,6);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT l.LineId,l.MaterialLotId,l.FreeQty FROM #Lot l JOIN #Target t ON t.LineId=l.LineId
        WHERE l.FreeQty>0
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine g WHERE g.DeliverySessionLineId=t.LineId AND g.Status<>'VOID' AND g.LotChain=t.Chain)
        ORDER BY l.LineId,l.LotNo;
    OPEN c; FETCH NEXT FROM c INTO @LineId,@LotId,@Free;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_FgCombine_Pick @Site=@Site,@LineId=@LineId,@LotId=@LotId,@Need=@Free;
        FETCH NEXT FROM c INTO @LineId,@LotId,@Free;
    END;
    CLOSE c; DEALLOCATE c;

    SELECT t.LineId AS DeliverySessionLineId,t.Mh AS MH,ISNULL(s.DeliveryHour,N'') AS GG,t.Chain AS LG,
           n.NeedQty,n.NeedQty-ISNULL(sh.ShortQty,0) AS ReadyQty,ISNULL(sh.ShortQty,0) AS ShortQty,ISNULL(sp.Splits,0) AS SplitExpected,
           CASE WHEN g.FgLotCombineId IS NOT NULL THEN N'RECORDED' WHEN ISNULL(sh.ShortQty,0)>0 THEN N'SHORT' ELSE N'READY' END AS PlanStatus,
           ISNULL(g.CombineNo,N'') AS CombineNo,
           ISNULL(d.Detail,N'') AS ShortDetail
    FROM #Target t
    JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=@DeliverySessionId
    OUTER APPLY(SELECT SUM(NeedQty) AS NeedQty FROM #Lot WHERE LineId=t.LineId) n
    OUTER APPLY(SELECT SUM(TakeQty) AS ShortQty FROM #Pick WHERE LineId=t.LineId AND Action='SHORT') sh
    OUTER APPLY(SELECT COUNT(*) AS Splits FROM #Pick WHERE LineId=t.LineId AND Action='SPLIT') sp
    LEFT JOIN MES.FVN_FgLotCombine g ON g.DeliverySessionLineId=t.LineId AND g.Status<>'VOID' AND g.LotChain=t.Chain
    OUTER APPLY
    (
        SELECT STUFF((SELECT N'; '+l2.LotNo+N': cần '+CONVERT(nvarchar(20),CONVERT(bigint,l2.FreeQty))
                             +N', có thùng '+CONVERT(nvarchar(20),CONVERT(bigint,l2.FreeQty-p.TakeQty))
                             +N', thiếu '+CONVERT(nvarchar(20),CONVERT(bigint,p.TakeQty))+N' (kho cần tạo thùng HU)'
                      FROM #Pick p JOIN #Lot l2 ON l2.LineId=p.LineId AND l2.MaterialLotId=p.MaterialLotId
                      WHERE p.LineId=t.LineId AND p.Action='SHORT' ORDER BY l2.LotNo
                      FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS Detail
    ) d
    ORDER BY t.LineId;
END;
GO

/* ==================== 4. Ghi nhận ghép khi bấm IN: dòng đủ được ghi nhận, dòng thiếu được đánh dấu ==================== */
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

    CREATE TABLE #Lot(LineId bigint NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,
                      NeedQty decimal(19,6) NOT NULL,FreeQty decimal(19,6) NOT NULL,PRIMARY KEY(LineId,MaterialLotId));
    CREATE TABLE #Target(LineId bigint NOT NULL PRIMARY KEY,PartNo nvarchar(100) NOT NULL,Mh nvarchar(100) NOT NULL,Chain nvarchar(1000) NOT NULL);
    CREATE TABLE #Pick(LineId bigint NOT NULL,MaterialLotId bigint NOT NULL,Seq int NOT NULL,HandlingUnitId bigint NULL,QrPayload nvarchar(120) NULL,
                       Eff decimal(19,6) NOT NULL,TakeQty decimal(19,6) NOT NULL,Action varchar(5) NOT NULL);
    EXEC MES.usp_FVN_FgCombine_Targets @DeliverySessionId=@DeliverySessionId;
    DELETE t FROM #Target t WHERE NOT EXISTS(SELECT 1 FROM #Pair p WHERE p.Mh=t.Mh AND p.Chain=t.Chain);
    IF NOT EXISTS(SELECT 1 FROM #Target) THROW 61950,N'Các dòng đã chọn không còn khớp danh sách ghép của phiên (LOT đã đổi). Bấm KIỂM TRA GHÉP LOT lại.',1;

    CREATE TABLE #Result(Mh nvarchar(100) NOT NULL,DeliverySessionLineId bigint NOT NULL,FgLotCombineId bigint NULL,CombineNo nvarchar(20) NULL,QrPayload nvarchar(40) NULL,
                         LotChain nvarchar(1000) NOT NULL,TotalQty decimal(19,6) NOT NULL,PackQty decimal(19,6) NULL,SplitCount int NOT NULL,IsReplay bit NOT NULL,
                         ResultStatus varchar(8) NOT NULL,ShortQty decimal(19,6) NOT NULL,ShortDetail nvarchar(1000) NULL);
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @LineId bigint,@PartNo nvarchar(100),@Mh nvarchar(100),@Chain nvarchar(1000);
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT LineId,PartNo,Mh,Chain FROM #Target ORDER BY LineId;
        OPEN c; FETCH NEXT FROM c INTO @LineId,@PartNo,@Mh,@Chain;
        WHILE @@FETCH_STATUS=0
        BEGIN
            DECLARE @Res nvarchar(255)=N'FVN_FGCOMBINE:'+CONVERT(nvarchar(20),@LineId),@Lk int;
            EXEC @Lk=sys.sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
            IF @Lk<0 THROW 61951,N'Không khóa được dòng giao để ghép, thử lại sau.',1;

            DECLARE @OldId bigint=NULL,@OldChain nvarchar(1000)=NULL;
            SELECT @OldId=FgLotCombineId,@OldChain=LotChain FROM MES.FVN_FgLotCombine WHERE DeliverySessionLineId=@LineId AND Status<>'VOID';
            IF @OldId IS NOT NULL AND @OldChain=@Chain
            BEGIN
                INSERT #Result(Mh,DeliverySessionLineId,FgLotCombineId,CombineNo,QrPayload,LotChain,TotalQty,PackQty,SplitCount,IsReplay,ResultStatus,ShortQty,ShortDetail)
                SELECT @Mh,g.DeliverySessionLineId,g.FgLotCombineId,g.CombineNo,g.QrPayload,g.LotChain,g.TotalQty,g.PackQty,0,1,'REPLAY',0,NULL
                FROM MES.FVN_FgLotCombine g WHERE g.FgLotCombineId=@OldId;
                FETCH NEXT FROM c INTO @LineId,@PartNo,@Mh,@Chain; CONTINUE;
            END;
            IF @OldId IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE FgLotCombineId=@OldId AND Status='ISSUED')
                THROW 61952,N'Tem ghép của dòng này đã dùng (ISSUED), không thay được.',1;

            /* Chọn thùng cho từng LOT (khóa LOT theo thứ tự cố định để tránh deadlock). */
            DELETE #Pick WHERE LineId=@LineId;
            DECLARE @LotId bigint,@Free decimal(19,6);
            DECLARE lc CURSOR LOCAL FAST_FORWARD FOR SELECT MaterialLotId,FreeQty FROM #Lot WHERE LineId=@LineId AND FreeQty>0 ORDER BY MaterialLotId;
            OPEN lc; FETCH NEXT FROM lc INTO @LotId,@Free;
            WHILE @@FETCH_STATUS=0
            BEGIN
                DECLARE @LotRes nvarchar(255)=N'FVN_FGCOMBINE_LOT:'+CONVERT(nvarchar(20),@LotId),@Lk2 int;
                EXEC @Lk2=sys.sp_getapplock @Resource=@LotRes,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
                IF @Lk2<0 THROW 61951,N'Không khóa được LOT để chọn thùng ghép, thử lại sau.',1;
                EXEC MES.usp_FVN_FgCombine_Pick @Site=@Site,@LineId=@LineId,@LotId=@LotId,@Need=@Free;
                FETCH NEXT FROM lc INTO @LotId,@Free;
            END;
            CLOSE lc; DEALLOCATE lc;

            /* Thiếu thùng: không ghi nhận dòng này, các dòng khác vẫn được ghi nhận. */
            IF EXISTS(SELECT 1 FROM #Pick WHERE LineId=@LineId AND Action='SHORT')
            BEGIN
                INSERT #Result(Mh,DeliverySessionLineId,FgLotCombineId,CombineNo,QrPayload,LotChain,TotalQty,PackQty,SplitCount,IsReplay,ResultStatus,ShortQty,ShortDetail)
                SELECT @Mh,@LineId,NULL,NULL,NULL,@Chain,(SELECT SUM(NeedQty) FROM #Lot WHERE LineId=@LineId),
                       (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=@Site AND ic.Code=@PartNo),
                       0,0,'SHORT',(SELECT SUM(TakeQty) FROM #Pick WHERE LineId=@LineId AND Action='SHORT'),
                       LEFT(STUFF((SELECT N'; '+l2.LotNo+N': cần '+CONVERT(nvarchar(20),CONVERT(bigint,l2.FreeQty))
                                          +N', có thùng '+CONVERT(nvarchar(20),CONVERT(bigint,l2.FreeQty-p.TakeQty))
                                          +N', thiếu '+CONVERT(nvarchar(20),CONVERT(bigint,p.TakeQty))
                                   FROM #Pick p JOIN #Lot l2 ON l2.LineId=p.LineId AND l2.MaterialLotId=p.MaterialLotId
                                   WHERE p.LineId=@LineId AND p.Action='SHORT' ORDER BY l2.LotNo
                                   FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'')+N' (kho cần tạo thùng HU)',1000);
                FETCH NEXT FROM c INTO @LineId,@PartNo,@Mh,@Chain; CONTINUE;
            END;

            IF @OldId IS NOT NULL
                UPDATE MES.FVN_FgLotCombine SET Status='VOID',ClosedAtUtc=SYSUTCDATETIME(),VoidReason=N'SUPERSEDED: chuỗi LOT của dòng giao đã đổi' WHERE FgLotCombineId=@OldId;

            INSERT MES.FVN_FgLotCombine(SiteCode,PartNo,DeliverySessionId,DeliverySessionLineId,TotalQty,LotCount,LotChain,PackQty,IdempotencyKey,CreatedBy)
            SELECT @Site,@PartNo,@DeliverySessionId,@LineId,SUM(NeedQty),COUNT(*),@Chain,
                   (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=@Site AND ic.Code=@PartNo),
                   N'FGC:'+CONVERT(nvarchar(36),NEWID()),@ActorCode
            FROM #Lot WHERE LineId=@LineId;
            DECLARE @CombineId bigint=SCOPE_IDENTITY(),@Seq int=0,@Splits int=0;

            /* (a) Thùng đã quét QR trong phiên. */
            INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source)
            SELECT @CombineId,ROW_NUMBER() OVER(ORDER BY s.HandlingUnitId),s.HandlingUnitId,a.MaterialLotId,SUM(a.AllocatedQty),'SCANNED'
            FROM MES.FVN_DeliveryAllocation a JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId AND s.HandlingUnitId IS NOT NULL
            WHERE a.DeliverySessionId=@DeliverySessionId AND a.DeliverySessionLineId=@LineId AND a.AllocationStatus IN('ALLOCATED','POSTED')
            GROUP BY s.HandlingUnitId,a.MaterialLotId;
            SET @Seq=(SELECT COUNT(*) FROM MES.FVN_FgLotCombineLine WHERE FgLotCombineId=@CombineId);

            /* (b) Thùng đã chọn ở trên: nguyên thùng, hoặc tách thật thùng cuối. */
            DECLARE @PHu bigint,@PQr nvarchar(120),@PEff decimal(19,6),@PTake decimal(19,6),@PAct varchar(5),@NewHu bigint,@QtyList nvarchar(100),@SplitKey nvarchar(170);
            DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
                SELECT MaterialLotId,HandlingUnitId,QrPayload,Eff,TakeQty,Action FROM #Pick WHERE LineId=@LineId ORDER BY MaterialLotId,Seq;
            OPEN pc; FETCH NEXT FROM pc INTO @LotId,@PHu,@PQr,@PEff,@PTake,@PAct;
            WHILE @@FETCH_STATUS=0
            BEGIN
                SET @Seq+=1;
                IF @PAct='WHOLE'
                    INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@PHu,@LotId,@PEff,'FIFO_WHOLE');
                ELSE
                BEGIN
                    SET @QtyList=CONVERT(nvarchar(30),CONVERT(bigint,@PEff-@PTake))+N';'+CONVERT(nvarchar(30),CONVERT(bigint,@PTake));
                    SET @SplitKey=N'FGC:'+CONVERT(nvarchar(20),@CombineId)+N':'+CONVERT(nvarchar(20),@PHu);
                    EXEC MES.usp_FVN_FgHU_SplitMulti @SiteCode=@Site,@SourceQrPayload=@PQr,@QuantityList=@QtyList,
                         @Reason=N'Tách thùng để ghép LOT khi giao hàng',@ActorCode=@ActorCode,@IdempotencyKey=@SplitKey,
                         @FirstNewHuId=@NewHu OUTPUT,@ReturnResult=0;
                    SET @Splits+=1;
                    INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@NewHu,@LotId,@PTake,'FIFO_SPLIT');
                END;
                FETCH NEXT FROM pc INTO @LotId,@PHu,@PQr,@PEff,@PTake,@PAct;
            END;
            CLOSE pc; DEALLOCATE pc;

            IF (SELECT SUM(Qty) FROM MES.FVN_FgLotCombineLine WHERE FgLotCombineId=@CombineId)<>(SELECT SUM(NeedQty) FROM #Lot WHERE LineId=@LineId)
                THROW 61954,N'Tổng SL các thùng trong chứng từ không bằng SL đã phân bổ của dòng giao.',1;
            INSERT #Result(Mh,DeliverySessionLineId,FgLotCombineId,CombineNo,QrPayload,LotChain,TotalQty,PackQty,SplitCount,IsReplay,ResultStatus,ShortQty,ShortDetail)
            SELECT @Mh,g.DeliverySessionLineId,g.FgLotCombineId,g.CombineNo,g.QrPayload,g.LotChain,g.TotalQty,g.PackQty,@Splits,0,'RECORDED',0,NULL
            FROM MES.FVN_FgLotCombine g WHERE g.FgLotCombineId=@CombineId;
            FETCH NEXT FROM c INTO @LineId,@PartNo,@Mh,@Chain;
        END;
        CLOSE c; DEALLOCATE c;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
    SELECT Mh,DeliverySessionLineId,FgLotCombineId,CombineNo,QrPayload,LotChain,TotalQty,PackQty,SplitCount,IsReplay,
           CASE WHEN PackQty>0 AND TotalQty>PackQty THEN 1 ELSE 0 END AS ExceedsPackQty,ResultStatus,ShortQty,ShortDetail
    FROM #Result ORDER BY DeliverySessionLineId;
END;
GO

/* ==================== 5. Thùng cần dán tem lại sau khi tách ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_CartonQrs',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotCombine_CartonQrs AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotCombine_CartonQrs @FgLotCombineIds nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(ISNULL(@FgLotCombineIds,N''),N';',N'</i><i>')+N'</i></r>');
    DECLARE @Ids TABLE(Id bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT TRY_CONVERT(bigint,LTRIM(RTRIM(T.C.value('.','nvarchar(40)')))) FROM @Xml.nodes('/r/i') T(C)
    WHERE TRY_CONVERT(bigint,LTRIM(RTRIM(T.C.value('.','nvarchar(40)')))) IS NOT NULL;

    /* Thùng mới (phần tách ra) và thùng gốc (đã giảm SL): cả hai đều phải có tem mới. */
    SELECT x.FgLotCombineId,x.QrPayload,x.Role
    FROM
    (
        SELECT y.FgLotCombineId,h.QrPayload,N'NEW' AS Role,0 AS Ord,y.LineSeq,h.HandlingUnitId
        FROM MES.FVN_FgLotCombineLine y JOIN @Ids i ON i.Id=y.FgLotCombineId
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=y.HandlingUnitId
        WHERE y.Source='FIFO_SPLIT'
        UNION
        SELECT y.FgLotCombineId,sh.QrPayload,N'SOURCE',1,y.LineSeq,sh.HandlingUnitId
        FROM MES.FVN_FgLotCombineLine y JOIN @Ids i ON i.Id=y.FgLotCombineId
        JOIN MES.FVN_HandlingUnitSplitMergeLine tl ON tl.HandlingUnitId=y.HandlingUnitId AND tl.LineRole='TARGET'
        JOIN MES.FVN_HandlingUnitSplitMergeLine sl ON sl.SplitMergeId=tl.SplitMergeId AND sl.LineRole='SOURCE'
        JOIN MES.FVN_HandlingUnit sh ON sh.HandlingUnitId=sl.HandlingUnitId
        WHERE y.Source='FIFO_SPLIT'
    ) x
    ORDER BY x.FgLotCombineId,x.Ord,x.LineSeq,x.HandlingUnitId;
END;
GO

/* ==================== 6. Đã in / giải phóng ==================== */
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_MarkPrinted',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotCombine_MarkPrinted AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotCombine_MarkPrinted @FgLotCombineIds nvarchar(max),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 61974,N'Người thao tác là bắt buộc.',1;
    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(ISNULL(@FgLotCombineIds,N''),N';',N'</i><i>')+N'</i></r>');
    UPDATE g SET PrintedAtUtc=ISNULL(g.PrintedAtUtc,SYSUTCDATETIME()),PrintedBy=ISNULL(g.PrintedBy,@ActorCode),PrintCount=g.PrintCount+1
    FROM MES.FVN_FgLotCombine g
    WHERE g.Status IN('OPEN','ISSUED')
      AND g.FgLotCombineId IN(SELECT TRY_CONVERT(bigint,LTRIM(RTRIM(T.C.value('.','nvarchar(40)')))) FROM @Xml.nodes('/r/i') T(C));
    SELECT @@ROWCOUNT AS MarkedCount;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_ReleaseSession',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotCombine_ReleaseSession AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotCombine_ReleaseSession @DeliverySessionId uniqueidentifier,@Reason nvarchar(400),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 61975,N'Cần lý do và người thao tác.',1;
    /* Chỉ chứng từ OPEN (chưa giao). Thùng đã tách thật vẫn giữ nguyên SL mới: tách thật là sự thật vật lý, không hoàn tác ở đây. */
    UPDATE MES.FVN_FgLotCombine SET Status='VOID',ClosedAtUtc=SYSUTCDATETIME(),VoidReason=LEFT(@Reason+N' ('+@ActorCode+N')',400)
    WHERE DeliverySessionId=@DeliverySessionId AND Status='OPEN';
    SELECT @@ROWCOUNT AS ReleasedCount;
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('291',N'FG combine plan, partial print on shortage, partial cartons first, carton relabel list, printed state');
GO
