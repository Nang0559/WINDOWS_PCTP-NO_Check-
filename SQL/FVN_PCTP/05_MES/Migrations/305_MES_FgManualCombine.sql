/*
 Migration 305: GHÉP LOT THỦ CÔNG thành phẩm - không cần đơn hàng / phiên giao, chỉ dùng tồn thùng HU.
   - Người dùng quét >= 2 thùng (>= 2 LOT). SL ghép mặc định = quy cách (MinCloseQty), hoặc số nhỏ hơn nhập tay.
   - Lấy theo FIFO trong các thùng đã quét; thùng lấy một phần thì TÁCH THẬT (usp_FVN_FgHU_SplitMulti).
   - FIFO toàn kho chỉ CẢNH BÁO (lưu vào IssueWarning), không khóa.
   - Chứng từ dùng chung MES.FVN_FgLotCombine (DeliverySessionId/LineId = NULL). Sổ cái tồn không đổi.
   - Khi mọi thùng của phiếu đã giao (POSTED) phiếu chuyển ISSUED.
 Cần 291. SQL Server 2016. CHƯA chạy thử trên SQL Server. THROW 62600-62619. Rollback: Rollback/305_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62600,N'Migration 305 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291') THROW 62601,N'Cần áp dụng migration 291 trước 305.',1;
GO
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_FgLotCombine') AND name=N'DeliverySessionLineId' AND is_nullable=0)
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        DROP INDEX UX_FVN_FgLotCombine_ActiveLine ON MES.FVN_FgLotCombine;
        ALTER TABLE MES.FVN_FgLotCombine DROP CONSTRAINT FK_FVN_FgLotCombine_Line;
        ALTER TABLE MES.FVN_FgLotCombine ALTER COLUMN DeliverySessionId uniqueidentifier NULL;
        ALTER TABLE MES.FVN_FgLotCombine ALTER COLUMN DeliverySessionLineId bigint NULL;
        ALTER TABLE MES.FVN_FgLotCombine WITH CHECK ADD CONSTRAINT FK_FVN_FgLotCombine_Line
            FOREIGN KEY(DeliverySessionLineId) REFERENCES MES.FVN_DeliverySessionLine(DeliverySessionLineId);
        CREATE UNIQUE INDEX UX_FVN_FgLotCombine_ActiveLine ON MES.FVN_FgLotCombine(DeliverySessionLineId)
            WHERE Status<>'VOID' AND DeliverySessionLineId IS NOT NULL;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'IssueWarning') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD IssueWarning nvarchar(2000) NULL;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgManualCombine',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgManualCombine AS RETURN 0;');
GO
/* @CartonsXml: <r><c qr="FVN-HU:..." qty="SL hệ thống đang hiển thị"/></r>. @Commit=0: chỉ tính; @Commit=1: ghi nhận. */
ALTER PROCEDURE MES.usp_FVN_FgManualCombine
    @SiteCode nvarchar(30),@CartonsXml xml,@TargetQty decimal(19,6)=NULL,@Commit bit=0,
    @ActorCode nvarchar(128)=NULL,@IdempotencyKey nvarchar(150)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @Commit=1 AND (@ActorCode IS NULL OR @IdempotencyKey IS NULL) THROW 62602,N'Thiếu người thao tác hoặc khóa idempotency.',1;

    DECLARE @Key nvarchar(180)=N'FGM:'+@IdempotencyKey,@CombineId bigint=NULL,@PartNo nvarchar(100),@Pack decimal(19,6),
            @Target decimal(19,6),@Scanned decimal(19,6),@Problem nvarchar(500),@Warn nvarchar(2000),@Chain nvarchar(1000),
            @Lots int=0,@Splits int=0,@MaxKey nvarchar(40);
    CREATE TABLE #In(Qr nvarchar(120) NOT NULL,SeenQty decimal(19,6) NULL);
    INSERT #In(Qr,SeenQty)
    SELECT LTRIM(RTRIM(T.C.value('@qr','nvarchar(120)'))),TRY_CONVERT(decimal(19,6),T.C.value('@qty','nvarchar(40)'))
    FROM @CartonsXml.nodes('/r/c') T(C);
    IF NOT EXISTS(SELECT 1 FROM #In) THROW 62603,N'Chưa quét thùng nào.',1;
    IF EXISTS(SELECT 1 FROM #In GROUP BY Qr HAVING COUNT(*)>1) THROW 62604,N'Một thùng được quét hai lần.',1;

    CREATE TABLE #S(HandlingUnitId bigint NOT NULL PRIMARY KEY,Qr nvarchar(120) NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,
                    LotNo nvarchar(120) NOT NULL,Eff decimal(19,6) NOT NULL,TakeQty decimal(19,6) NOT NULL,FifoKey nvarchar(40) NULL,IsFree bit NOT NULL);
    BEGIN TRY
        IF @Commit=1
        BEGIN
            BEGIN TRANSACTION;
            SELECT @CombineId=FgLotCombineId FROM MES.FVN_FgLotCombine WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@Key;
            IF @CombineId IS NOT NULL GOTO Done;

            /* Cùng khóa theo LOT với ghép tự động (290) để hai luồng không chọn trùng thùng. */
            DECLARE @LotId bigint,@Res nvarchar(255),@Lk int;
            DECLARE lk CURSOR LOCAL FAST_FORWARD FOR
                SELECT DISTINCT b.MaterialLotId FROM MES.vw_FVN_FgCartonBalance b JOIN #In i ON i.Qr=b.QrPayload
                WHERE b.SiteCode=@SiteCode ORDER BY b.MaterialLotId;
            OPEN lk; FETCH NEXT FROM lk INTO @LotId;
            WHILE @@FETCH_STATUS=0
            BEGIN
                SET @Res=N'FVN_FGCOMBINE_LOT:'+CONVERT(nvarchar(20),@LotId);
                EXEC @Lk=sys.sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
                IF @Lk<0 THROW 62605,N'Không khóa được LOT, thử lại sau.',1;
                FETCH NEXT FROM lk INTO @LotId;
            END;
            CLOSE lk; DEALLOCATE lk;
            DECLARE @Locked int;
            SELECT @Locked=COUNT(*) FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) WHERE h.SiteCode=@SiteCode AND h.QrPayload IN(SELECT Qr FROM #In);
        END;

        INSERT #S(HandlingUnitId,Qr,PartNo,MaterialLotId,LotNo,Eff,TakeQty,FifoKey,IsFree)
        SELECT b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,ml.LotNo,b.EffectiveQty,0,MES.ufn_FVN_FgLotFifoKey(ml.LotNo),b.IsFree
        FROM #In i
        JOIN MES.vw_FVN_FgCartonBalance b ON b.SiteCode=@SiteCode AND b.QrPayload=i.Qr
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=b.MaterialLotId;
        IF (SELECT COUNT(*) FROM #S)<>(SELECT COUNT(*) FROM #In) THROW 62606,N'Có QR không phải thùng thành phẩm của Site này.',1;
        IF EXISTS(SELECT 1 FROM #S WHERE IsFree=0)
            THROW 62607,N'Có thùng không dùng được: đã giao / bị giữ, đang trong tem ghép khác, chưa SEALED hoặc chưa được kho nhận đủ.',1;
        IF (SELECT COUNT(DISTINCT PartNo) FROM #S)>1 THROW 62608,N'Các thùng quét khác mã hàng.',1;
        IF EXISTS(SELECT 1 FROM #S WHERE Eff<>ROUND(Eff,0)) THROW 62609,N'SL thùng phải là số nguyên.',1;
        IF @Commit=1 AND EXISTS(SELECT 1 FROM #In i JOIN #S s ON s.Qr=i.Qr WHERE i.SeenQty IS NULL OR i.SeenQty<>s.Eff)
            THROW 62610,N'SL trong thùng đã thay đổi so với lúc quét. Quét lại.',1;

        SELECT @PartNo=MAX(PartNo),@Scanned=SUM(Eff) FROM #S;
        SELECT TOP (1) @Pack=NULLIF(ic.MinCloseQty,0) FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=@SiteCode AND ic.Code=@PartNo;
        SET @Target=ISNULL(@TargetQty,@Pack);
        SET @Problem=CASE
            WHEN @Target IS NULL THEN N'Mã hàng chưa khai quy cách đóng gói: bỏ chọn mặc định và nhập số lượng.'
            WHEN @Target<=0 OR @Target<>ROUND(@Target,0) THEN N'SL ghép phải là số nguyên dương.'
            WHEN @Pack IS NOT NULL AND @Target>@Pack THEN N'SL ghép vượt quy cách đóng gói.'
            WHEN @Scanned<@Target THEN N'Mới quét '+CONVERT(nvarchar(20),CONVERT(bigint,@Scanned))+N', cần '+CONVERT(nvarchar(20),CONVERT(bigint,@Target))+N': quét thêm thùng.'
        END;

        IF @Problem IS NULL
        BEGIN
            ;WITH x AS(SELECT TakeQty,Eff,SUM(Eff) OVER(ORDER BY FifoKey,Eff,HandlingUnitId ROWS UNBOUNDED PRECEDING) AS CumEnd FROM #S)
            UPDATE x SET TakeQty=CASE WHEN CumEnd-Eff>=@Target THEN 0 WHEN CumEnd<=@Target THEN Eff ELSE @Target-(CumEnd-Eff) END;

            SELECT @Lots=COUNT(DISTINCT MaterialLotId),@MaxKey=MAX(FifoKey) FROM #S WHERE TakeQty>0;
            IF @Lots<2 SET @Problem=N'Phiếu ghép cần ít nhất 2 LOT khác nhau (một LOT thì dùng Tách LOT).';

            SELECT @Chain=STUFF((SELECT N','+s.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,SUM(s.TakeQty)))
                                 FROM #S s WHERE s.TakeQty>0 GROUP BY s.LotNo ORDER BY s.LotNo
                                 FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N'');

            /* FIFO toàn kho: còn tồn rảnh của LOT cũ hơn LOT mới nhất đang lấy => chỉ cảnh báo. */
            SELECT @Warn=LEFT(STUFF((
                SELECT TOP (5) N'; '+q.LotNo+N' còn '+CONVERT(nvarchar(20),CONVERT(bigint,q.LeftQty))
                FROM
                (
                    SELECT ml.LotNo,MES.ufn_FVN_FgLotFifoKey(ml.LotNo) AS FifoKey,
                           SUM(b.EffectiveQty)-ISNULL((SELECT SUM(s.TakeQty) FROM #S s WHERE s.MaterialLotId=b.MaterialLotId),0) AS LeftQty
                    FROM MES.vw_FVN_FgCartonBalance b
                    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=b.MaterialLotId
                    WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo AND b.IsFree=1 AND b.EffectiveQty>0
                    GROUP BY b.MaterialLotId,ml.LotNo
                ) q
                WHERE q.FifoKey<@MaxKey AND q.LeftQty>0
                ORDER BY q.FifoKey,q.LotNo
                FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N''),2000);
        END;

        IF @Commit=1
        BEGIN
            IF @Problem IS NOT NULL THROW 62611,@Problem,1;
            INSERT MES.FVN_FgLotCombine(SiteCode,PartNo,DeliverySessionId,DeliverySessionLineId,TotalQty,LotCount,LotChain,PackQty,IdempotencyKey,CreatedBy,IssueWarning)
            VALUES(@SiteCode,@PartNo,NULL,NULL,@Target,@Lots,@Chain,@Pack,@Key,@ActorCode,@Warn);
            SET @CombineId=SCOPE_IDENTITY();

            DECLARE @Hu bigint,@Qr nvarchar(120),@Eff decimal(19,6),@Take decimal(19,6),@Lot bigint,@Seq int=0,@NewHu bigint,
                    @QtyList nvarchar(100),@SplitKey nvarchar(170);
            DECLARE c CURSOR LOCAL STATIC FOR
                SELECT HandlingUnitId,Qr,Eff,TakeQty,MaterialLotId FROM #S WHERE TakeQty>0 ORDER BY FifoKey,Eff,HandlingUnitId;
            OPEN c; FETCH NEXT FROM c INTO @Hu,@Qr,@Eff,@Take,@Lot;
            WHILE @@FETCH_STATUS=0
            BEGIN
                SET @Seq+=1;
                IF @Take<@Eff
                BEGIN
                    SET @QtyList=CONVERT(nvarchar(30),CONVERT(bigint,@Eff-@Take))+N';'+CONVERT(nvarchar(30),CONVERT(bigint,@Take));
                    SET @SplitKey=N'FGM:'+CONVERT(nvarchar(20),@CombineId)+N':'+CONVERT(nvarchar(20),@Hu);
                    SET @NewHu=NULL;
                    EXEC MES.usp_FVN_FgHU_SplitMulti @SiteCode=@SiteCode,@SourceQrPayload=@Qr,@QuantityList=@QtyList,
                         @Reason=N'Tách thùng để ghép LOT thủ công',@ActorCode=@ActorCode,@IdempotencyKey=@SplitKey,
                         @FirstNewHuId=@NewHu OUTPUT,@ReturnResult=0;
                    INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@NewHu,@Lot,@Take,'FIFO_SPLIT');
                    SET @Splits+=1;
                END
                ELSE
                    INSERT MES.FVN_FgLotCombineLine(FgLotCombineId,LineSeq,HandlingUnitId,MaterialLotId,Qty,Source) VALUES(@CombineId,@Seq,@Hu,@Lot,@Take,'SCANNED');
                FETCH NEXT FROM c INTO @Hu,@Qr,@Eff,@Take,@Lot;
            END;
            CLOSE c; DEALLOCATE c;
            IF (SELECT SUM(Qty) FROM MES.FVN_FgLotCombineLine WHERE FgLotCombineId=@CombineId)<>@Target
                THROW 62612,N'Tổng SL các thùng của phiếu không khớp SL ghép.',1;
        END;
Done:
        IF @Commit=1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    IF @Commit=1
    BEGIN
        /* Đọc lại từ chứng từ (đúng cả khi gọi lặp cùng khóa). */
        SELECT g.FgLotCombineId,g.CombineNo,g.PartNo,g.PackQty,g.TotalQty AS TargetQty,g.TotalQty AS ScannedQty,g.LotChain,g.LotCount,
               CONVERT(nvarchar(500),NULL) AS Problem,g.IssueWarning AS FifoWarning,
               (SELECT COUNT(*) FROM MES.FVN_FgLotCombineLine y WHERE y.FgLotCombineId=g.FgLotCombineId AND y.Source='FIFO_SPLIT') AS SplitCount
        FROM MES.FVN_FgLotCombine g WHERE g.FgLotCombineId=@CombineId AND g.Status<>'VOID';
        IF @@ROWCOUNT=0 THROW 62613,N'Phiếu ghép của yêu cầu này đã bị hủy. Quét lại từ đầu.',1;
        RETURN;
    END;

    SELECT CONVERT(bigint,NULL) AS FgLotCombineId,CONVERT(nvarchar(20),NULL) AS CombineNo,@PartNo AS PartNo,@Pack AS PackQty,@Target AS TargetQty,
           @Scanned AS ScannedQty,@Chain AS LotChain,@Lots AS LotCount,@Problem AS Problem,@Warn AS FifoWarning,
           (SELECT COUNT(*) FROM #S WHERE TakeQty>0 AND TakeQty<Eff) AS SplitCount;
    SELECT Qr AS QrPayload,LotNo,PartNo,Eff AS EffectiveQty,TakeQty FROM #S ORDER BY FifoKey,Eff,HandlingUnitId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgManualCombine_List',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgManualCombine_List AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgManualCombine_List @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (200) g.FgLotCombineId,g.CombineNo,g.PartNo,g.TotalQty,g.LotChain,g.CreatedBy,
           DATEADD(HOUR,7,g.CreatedAtUtc) AS CreatedAtVn,g.PrintCount,g.IssueWarning
    FROM MES.FVN_FgLotCombine g
    WHERE g.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode))) AND g.DeliverySessionId IS NULL AND g.Status='OPEN'
    ORDER BY g.FgLotCombineId DESC;
END;
GO
IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue;
GO
CREATE TRIGGER MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue ON MES.FVN_DeliveryAllocation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM inserted WHERE AllocationStatus='POSTED') RETURN;
    UPDATE g SET Status='ISSUED',ClosedAtUtc=SYSUTCDATETIME()
    FROM MES.FVN_FgLotCombine g
    WHERE g.Status='OPEN' AND g.DeliverySessionId IS NULL
      AND EXISTS(SELECT 1 FROM inserted i
                 JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
                 JOIN MES.FVN_FgLotCombineLine y ON y.HandlingUnitId=s.HandlingUnitId
                 WHERE y.FgLotCombineId=g.FgLotCombineId AND i.AllocationStatus='POSTED')
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y
                     WHERE y.FgLotCombineId=g.FgLotCombineId
                       AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                      JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
                                      WHERE s.HandlingUnitId=y.HandlingUnitId AND a.AllocationStatus='POSTED'));
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='305')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('305',N'Manual FG LOT combine from free carton stock (no delivery order)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='305';
GO
