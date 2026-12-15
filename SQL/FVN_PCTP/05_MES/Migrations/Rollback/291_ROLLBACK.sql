/* Rollback 291. Khôi phục usp_FVN_Delivery_RecordFgLotCombine của 290. Từ chối nếu đã có tem ghép đã in (dữ liệu truy vết). */
SET NOCOUNT ON; SET XACT_ABORT ON;
SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61990,N'Chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE PrintCount>0) THROW 61991,N'Đã có tem ghép đã in; không rollback để không mất dấu in.',1;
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
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgLotCombine_ReleaseSession;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgLotCombine_MarkPrinted;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgLotCombine_CartonQrs;
DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_FgCombinePlan;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgCombine_Pick;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgCombine_Targets;
GO
ALTER TABLE MES.FVN_FgLotCombine DROP CONSTRAINT DF_FVN_FgLotCombine_PrintCount;
ALTER TABLE MES.FVN_FgLotCombine DROP COLUMN PrintedAtUtc,PrintedBy,PrintCount;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='291';
GO
