/* Rollback 239: restore usp_FVN_Delivery_TakeLot (134) and usp_FVN_Delivery_ConfirmStockPlan (118). */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61701,N'Rollback 239 chỉ chạy trong FVN_PCTP.',1;
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_TakeLot
    @SiteCode       nvarchar(30),
    @DeliveryKind   varchar(20),
    @CustomerNo     nvarchar(30),
    @CustomerPartNo nvarchar(100),
    @STT            int,
    @DeliveryQty    int,
    @QrStream       varchar(10) = 'MAIN'   -- MAIN = dbo.FVN_DocQrCode, DB = dbo.FVN_DocQrCodeDb
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @QrStream NOT IN ('MAIN','DB') THROW 52130, N'QrStream không hợp lệ (MAIN/DB).', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52131, N'Site không hoạt động.', 1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
        THROW 52132, N'Thiếu CustomerNo: không thể tra Cross Reference. Dừng, không đoán khách hàng.', 1;
    IF NULLIF(LTRIM(RTRIM(@CustomerPartNo)),N'') IS NULL OR @STT<=0 OR @DeliveryQty<=0
        THROW 52133, N'Thông tin mã hàng khách, STT hoặc số lượng giao không hợp lệ.', 1;

    DECLARE @OwnTran bit=0, @Savepoint bit=0, @sql nvarchar(max), @path nvarchar(max),
            @chosenCount int=0, @affected int=0, @qrTable sysname;
    SET @qrTable = CASE @QrStream WHEN 'MAIN' THEN N'FVN_DocQrCode' ELSE N'FVN_DocQrCodeDb' END;

    BEGIN TRY
        IF @@TRANCOUNT=0 BEGIN BEGIN TRANSACTION; SET @OwnTran=1; END
        ELSE BEGIN SAVE TRANSACTION FvnDeliveryTakeLot; SET @Savepoint=1; END;

        IF NOT EXISTS (SELECT 1 FROM dbo.FVN_DeliveryTmpLine WITH (UPDLOCK,HOLDLOCK)
                       WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
                         AND STT=@STT AND MAHANG=@CustomerPartNo AND SOLUONG=@DeliveryQty
                         AND ISNULL(LOT,N'')=N'')
            THROW 52134, N'Dòng phiếu không còn hợp lệ hoặc đã được xử lý.', 1;

        CREATE TABLE #QRData
        (
            QrRowId bigint NOT NULL PRIMARY KEY,
            STT int NULL,
            LOTFCC nvarchar(1000) NULL,
            SLTEMFCC int NOT NULL,
            SLTEMHVN int NOT NULL,
            PartNoFcc nvarchar(100) NULL
        );
        SET @sql = N'
          INSERT #QRData(QrRowId,STT,LOTFCC,SLTEMFCC,SLTEMHVN,PartNoFcc)
          SELECT QrRowId, STT,
                 LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(LOTFCC,CHAR(13),N''''),CHAR(10),N''''),CHAR(9),N''''))),
                 ISNULL(SLTEMFCC,0), ISNULL(SLTEMHVN,0), PartNoFcc
          FROM dbo.' + QUOTENAME(@qrTable) + N' WITH (UPDLOCK,HOLDLOCK)
          WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''')<>N''DG'' AND ISNULL(SLTEMFCC,0)>0
            AND NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(LOTFCC,CHAR(13),N''''),CHAR(10),N''''),CHAR(9),N''''))),N'''') IS NOT NULL;';
        EXEC sys.sp_executesql @sql, N'@site nvarchar(30),@ma nvarchar(100),@customer nvarchar(30),@kind varchar(20)', @SiteCode, @CustomerPartNo, @CustomerNo, @DeliveryKind;

        /* Part-code gate: every candidate QR row must carry a factory PartNo that is MATCH for this customer part. */
        DELETE q FROM #QRData q
        WHERE q.PartNoFcc IS NULL
           OR NOT EXISTS (SELECT 1 FROM MES.fn_FVN_DeliveryPartCheck(@SiteCode,@CustomerNo,@CustomerPartNo,q.PartNoFcc) c
                          WHERE c.CheckStatus='MATCH');

        /* Exact-sum QR selection (subset-sum), done separately per factory PartNo so variants are never mixed. */
        CREATE TABLE #DP(Qty int NOT NULL PRIMARY KEY, Path nvarchar(max) NOT NULL);
        CREATE TABLE #DPPrev(Qty int NOT NULL PRIMARY KEY, Path nvarchar(max) NOT NULL);
        DECLARE @partNo nvarchar(100), @chosenPart nvarchar(100), @matchedParts int=0;
        DECLARE PartCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT PartNoFcc FROM #QRData ORDER BY PartNoFcc;
        OPEN PartCursor;
        FETCH NEXT FROM PartCursor INTO @partNo;
        WHILE @@FETCH_STATUS=0
        BEGIN
            TRUNCATE TABLE #DP; INSERT #DP VALUES(0,N',');
            DECLARE @qrId bigint,@qrQty int;
            DECLARE QrCursor CURSOR LOCAL FAST_FORWARD FOR
                SELECT QrRowId,SLTEMFCC FROM #QRData WHERE PartNoFcc=@partNo ORDER BY ISNULL(STT,2147483647),QrRowId;
            OPEN QrCursor;
            FETCH NEXT FROM QrCursor INTO @qrId,@qrQty;
            WHILE @@FETCH_STATUS=0
            BEGIN
                IF @qrQty>0 AND @qrQty<=@DeliveryQty
                BEGIN
                    TRUNCATE TABLE #DPPrev;
                    INSERT #DPPrev SELECT Qty,Path FROM #DP;
                    INSERT #DP(Qty,Path)
                    SELECT p.Qty+@qrQty, p.Path+CONVERT(nvarchar(20),@qrId)+N','
                    FROM #DPPrev p
                    WHERE p.Qty+@qrQty<=@DeliveryQty
                      AND NOT EXISTS (SELECT 1 FROM #DP d WHERE d.Qty=p.Qty+@qrQty);
                    IF EXISTS (SELECT 1 FROM #DP WHERE Qty=@DeliveryQty) BREAK;
                END;
                FETCH NEXT FROM QrCursor INTO @qrId,@qrQty;
            END;
            CLOSE QrCursor; DEALLOCATE QrCursor;
            IF EXISTS (SELECT 1 FROM #DP WHERE Qty=@DeliveryQty)
            BEGIN
                SET @matchedParts+=1;
                IF @matchedParts=1 SELECT @chosenPart=@partNo, @path=Path FROM #DP WHERE Qty=@DeliveryQty;
            END;
            FETCH NEXT FROM PartCursor INTO @partNo;
        END;
        CLOSE PartCursor; DEALLOCATE PartCursor;

        IF @matchedParts>1
            THROW 52135, N'Nhiều mã nhà máy đều đủ số lượng cho dòng này. Không tự chọn: hãy quét tem FCC của đúng mã nhà máy.', 1;

        IF @path IS NULL
        BEGIN
            IF @OwnTran=1 COMMIT TRANSACTION;
            SELECT CAST(NULL AS nvarchar(1000)) AS LOTFCC, CAST(0 AS int) AS FCC, CAST(0 AS int) AS HVN, CAST(NULL AS nvarchar(100)) AS PartNo WHERE 1=0;
            RETURN;
        END;

        CREATE TABLE #Chosen(QrRowId bigint NOT NULL PRIMARY KEY);
        INSERT #Chosen
        SELECT DISTINCT TRY_CONVERT(bigint,value) FROM STRING_SPLIT(@path,N',')
        WHERE NULLIF(value,N'') IS NOT NULL AND TRY_CONVERT(bigint,value) IS NOT NULL;
        SELECT @chosenCount=COUNT(*) FROM #Chosen;
        IF @chosenCount=0 THROW 52136, N'Danh sách QR phân bổ rỗng.', 1;

        /* Decompose merged LOT payloads ("LOT1-32,LOT2-55") into LOT/qty. */
        CREATE TABLE #CtTmp(LOTFCC nvarchar(1000) NOT NULL PRIMARY KEY, SLTEMFCC int NOT NULL, SLTEMHVN int NOT NULL);
        DECLARE @lot nvarchar(1000),@fcc int,@hvn int,@pos int,@next int,@token nvarchar(1000),
                @hyphen int,@lotPart nvarchar(1000),@qtyPart int;
        DECLARE ChosenCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT q.LOTFCC,q.SLTEMFCC,q.SLTEMHVN FROM #QRData q JOIN #Chosen c ON c.QrRowId=q.QrRowId ORDER BY q.QrRowId;
        OPEN ChosenCursor;
        FETCH NEXT FROM ChosenCursor INTO @lot,@fcc,@hvn;
        WHILE @@FETCH_STATUS=0
        BEGIN
            IF CHARINDEX(N',',ISNULL(@lot,N''))>0
            BEGIN
                SET @pos=1;
                WHILE @pos<=LEN(@lot)
                BEGIN
                    SET @next=CHARINDEX(N',',@lot,@pos); IF @next=0 SET @next=LEN(@lot)+1;
                    SET @token=LTRIM(RTRIM(SUBSTRING(@lot,@pos,@next-@pos)));
                    SET @hyphen=CHARINDEX(N'-',@token);
                    IF @hyphen>1 AND @hyphen<LEN(@token)
                    BEGIN
                        SET @lotPart=LEFT(@token,@hyphen-1);
                        SET @qtyPart=TRY_CONVERT(int,SUBSTRING(@token,@hyphen+1,20));
                        IF @qtyPart>0
                        BEGIN
                            IF EXISTS (SELECT 1 FROM #CtTmp WHERE LOTFCC=@lotPart)
                                UPDATE #CtTmp SET SLTEMFCC=SLTEMFCC+@qtyPart,SLTEMHVN=SLTEMHVN+@qtyPart WHERE LOTFCC=@lotPart;
                            ELSE INSERT #CtTmp VALUES(@lotPart,@qtyPart,@qtyPart);
                        END;
                    END;
                    SET @pos=@next+1;
                END;
            END
            ELSE
            BEGIN
                IF EXISTS (SELECT 1 FROM #CtTmp WHERE LOTFCC=RTRIM(@lot))
                    UPDATE #CtTmp SET SLTEMFCC=SLTEMFCC+@fcc,SLTEMHVN=SLTEMHVN+@hvn WHERE LOTFCC=RTRIM(@lot);
                ELSE INSERT #CtTmp VALUES(RTRIM(@lot),@fcc,@hvn);
            END;
            FETCH NEXT FROM ChosenCursor INTO @lot,@fcc,@hvn;
        END;
        CLOSE ChosenCursor; DEALLOCATE ChosenCursor;

        DECLARE @LotTotal bigint;
        SELECT @LotTotal=SUM(CONVERT(bigint,SLTEMFCC)) FROM #CtTmp;
        IF @LotTotal IS NULL OR @LotTotal<>CONVERT(bigint,@DeliveryQty)
            THROW 52137, N'Tổng số lượng LOT sau khi phân rã không khớp số lượng dòng phiếu; hủy cấp phát.', 1;

        /* Claim QR rows atomically. */
        SET @sql = N'
          UPDATE q SET KETQUA=N''DG'', STTBAN=@stt, GIO=CONVERT(nvarchar(50),@stt)
          FROM dbo.' + QUOTENAME(@qrTable) + N' q JOIN #Chosen c ON c.QrRowId=q.QrRowId
          WHERE q.SiteCode=@site AND q.CustomerNo=@customer AND q.DeliveryKind=@kind AND ISNULL(q.KETQUA,N'''')<>N''DG'';
          SET @n=@@ROWCOUNT;';
        EXEC sys.sp_executesql @sql, N'@stt int,@site nvarchar(30),@customer nvarchar(30),@kind varchar(20),@n int OUTPUT', @STT, @SiteCode, @CustomerNo, @DeliveryKind, @affected OUTPUT;
        IF @affected<>@chosenCount
        BEGIN
            DECLARE @claimError nvarchar(2048)=CONCAT(N'QR đã bị tiến trình khác nhận; expected=',@chosenCount,N', actual=',@affected,N'.');
            THROW 52138, @claimError, 1;
        END;

        UPDATE dbo.FVN_DeliveryTmpLine
        SET TTPHIEU=N'Đã Thống Kê QR', STATUSDOC=N'OK', PartNo=@chosenPart
        WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
          AND STT=@STT AND MAHANG=@CustomerPartNo AND SOLUONG=@DeliveryQty AND ISNULL(LOT,N'')=N'';
        IF @@ROWCOUNT<>1 THROW 52139, N'Dòng phiếu thay đổi trong lúc cấp phát; hủy toàn bộ.', 1;

        SELECT LOTFCC, SLTEMFCC AS FCC, SLTEMHVN AS HVN, @chosenPart AS PartNo FROM #CtTmp ORDER BY LOTFCC;
        IF @OwnTran=1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','QrCursor')>=0 BEGIN CLOSE QrCursor; DEALLOCATE QrCursor; END;
        IF CURSOR_STATUS('local','ChosenCursor')>=0 BEGIN CLOSE ChosenCursor; DEALLOCATE ChosenCursor; END;
        IF CURSOR_STATUS('local','PartCursor')>=0 BEGIN CLOSE PartCursor; DEALLOCATE PartCursor; END;
        IF @OwnTran=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        ELSE IF @Savepoint=1 AND XACT_STATE()=1 ROLLBACK TRANSACTION FvnDeliveryTakeLot;
        THROW;
    END CATCH;
END;
GO
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_ConfirmStockPlan
    @SiteCode     nvarchar(30),
    @DeliveryKind varchar(20),
    @CustomerNo   nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52190, N'Site không hoạt động.', 1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
        THROW 52191, N'Thiếu CustomerNo.', 1;

    /* 1. Lines that carry a LOT payload and are not confirmed yet. */
    CREATE TABLE #Line(TmpLineId bigint NOT NULL PRIMARY KEY, STT int NOT NULL, MAHANG nvarchar(100) NOT NULL,
                       PartNo nvarchar(100) NULL, SOLUONG int NOT NULL, LOT nvarchar(1000) NOT NULL);
    INSERT #Line(TmpLineId,STT,MAHANG,PartNo,SOLUONG,LOT)
    SELECT TmpLineId,STT,MAHANG,PartNo,SOLUONG,LOT
    FROM dbo.FVN_DeliveryTmpLine
    WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
      AND NULLIF(LTRIM(RTRIM(LOT)),N'') IS NOT NULL AND ISNULL(STATUS,N'NG')<>N'OK';

    /* 2. LOT payload "LOT1-qty,LOT2-qty" -> (line, LOT, qty); the quantity follows the LAST hyphen (lot numbers may contain hyphens). */
    CREATE TABLE #Need(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NULL, NeedQty int NULL, BadToken nvarchar(500) NULL);
    INSERT #Need(TmpLineId,LotNo,NeedQty,BadToken)
    SELECT t.TmpLineId,
           CASE WHEN h.Pos>1 AND h.Pos<LEN(t.Token) AND TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20))>0
                THEN LEFT(t.Token,h.Pos-1) END,
           CASE WHEN h.Pos>1 AND h.Pos<LEN(t.Token) THEN TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20)) END,
           CASE WHEN NOT (h.Pos>1 AND h.Pos<LEN(t.Token) AND TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20))>0) THEN t.Token END
    FROM
    (
        SELECT l.TmpLineId, LTRIM(RTRIM(s.value)) AS Token
        FROM #Line l CROSS APPLY STRING_SPLIT(l.LOT, N',') s
        WHERE NULLIF(LTRIM(RTRIM(s.value)),N'') IS NOT NULL
    ) t
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'-',t.Token)=0 THEN 0
                             ELSE LEN(t.Token)-CHARINDEX(N'-',REVERSE(t.Token))+1 END AS Pos) h;

    CREATE TABLE #NeedLot(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NOT NULL, NeedQty int NOT NULL,
                          PRIMARY KEY(TmpLineId,LotNo));
    INSERT #NeedLot(TmpLineId,LotNo,NeedQty)
    SELECT TmpLineId,LotNo,SUM(NeedQty) FROM #Need WHERE LotNo IS NOT NULL GROUP BY TmpLineId,LotNo;

    /* 3. Allocation: oldest ImportDate first inside (SiteCode, factory PartNo, LOT). */
    CREATE TABLE #Alloc(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NOT NULL, SlotId int NOT NULL, SlotLotId int NOT NULL,
                        MaterialLotId bigint NULL, SlotQty int NOT NULL, TakeQty int NOT NULL, ImportDate datetime NULL);
    ;WITH s AS
    (
        SELECT n.TmpLineId,n.LotNo,n.NeedQty,sl.SlotId,sl.SlotLotId,sl.MaterialLotId,sl.Quantity AS SlotQty,sl.ImportDate,
               SUM(sl.Quantity) OVER (PARTITION BY n.TmpLineId,n.LotNo
                                      ORDER BY ISNULL(sl.ImportDate,'19000101'),sl.SlotLotId
                                      ROWS UNBOUNDED PRECEDING) AS Cum
        FROM #NeedLot n
        JOIN #Line l ON l.TmpLineId=n.TmpLineId AND l.PartNo IS NOT NULL
        JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0
    )
    INSERT #Alloc(TmpLineId,LotNo,SlotId,SlotLotId,MaterialLotId,SlotQty,TakeQty,ImportDate)
    SELECT TmpLineId,LotNo,SlotId,SlotLotId,MaterialLotId,SlotQty,
           CASE WHEN Cum-SlotQty>=NeedQty THEN 0 WHEN Cum>=NeedQty THEN NeedQty-(Cum-SlotQty) ELSE SlotQty END,
           ImportDate
    FROM s;
    DELETE FROM #Alloc WHERE TakeQty<=0;

    /* 4. One result set: allocation rows plus one problem row per defective line / LOT. */
    SELECT * FROM
    (
        SELECT l.STT, l.MAHANG AS CustomerPartNo, l.PartNo AS FactoryPartNo, n.LotNo, n.NeedQty,
               a.SlotId, a.SlotLotId, a.MaterialLotId, a.TakeQty, a.SlotQty AS SlotQtyBefore,
               CASE WHEN a.MaterialLotId IS NULL THEN 'NO_MES_LOT' ELSE 'OK' END AS PlanStatus,
               CAST(NULL AS nvarchar(300)) AS Detail
        FROM #Alloc a
        JOIN #NeedLot n ON n.TmpLineId=a.TmpLineId AND n.LotNo=a.LotNo
        JOIN #Line l ON l.TmpLineId=a.TmpLineId

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, n.LotNo, n.NeedQty, NULL, NULL, NULL,
               n.NeedQty-ISNULL(x.Taken,0), NULL,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.FVN_SlotLot o
                                 WHERE o.SiteCode=@SiteCode AND o.LotNo=n.LotNo AND o.Quantity>0
                                   AND o.ItemCode<>l.PartNo) THEN 'LOT_OTHER_PART' ELSE 'SHORT' END,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.FVN_SlotLot o
                                 WHERE o.SiteCode=@SiteCode AND o.LotNo=n.LotNo AND o.Quantity>0 AND o.ItemCode<>l.PartNo)
                    THEN N'LOT chỉ còn dưới mã nhà máy khác với PartNo của dòng; không trừ chéo biến thể.'
                    ELSE N'Không đủ tồn theo (Site, PartNo, LOT).' END
        FROM #NeedLot n
        JOIN #Line l ON l.TmpLineId=n.TmpLineId AND l.PartNo IS NOT NULL
        OUTER APPLY (SELECT SUM(a.TakeQty) AS Taken FROM #Alloc a WHERE a.TmpLineId=n.TmpLineId AND a.LotNo=n.LotNo) x
        WHERE n.NeedQty>ISNULL(x.Taken,0)

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, NULL, l.SOLUONG, NULL, NULL, NULL, NULL, NULL,
               'NO_FACTORY_PART', N'Dòng chưa có PartNo nhà máy (chưa qua TakeLot/quét tem FCC); không được dùng mã khách để trừ tồn.'
        FROM #Line l WHERE l.PartNo IS NULL

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, b.BadToken, NULL, NULL, NULL, NULL, NULL, NULL,
               'BAD_LOT_FORMAT', N'LOT payload không đúng dạng LOT-số lượng.'
        FROM #Need b JOIN #Line l ON l.TmpLineId=b.TmpLineId WHERE b.BadToken IS NOT NULL

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, NULL, l.SOLUONG, NULL, NULL, NULL, NULL, NULL,
               'QTY_MISMATCH', N'Tổng số lượng LOT khác SOLUONG của dòng giao.'
        FROM #Line l
        CROSS APPLY (SELECT SUM(NeedQty) AS Total FROM #NeedLot WHERE TmpLineId=l.TmpLineId) t
        WHERE ISNULL(t.Total,0)<>l.SOLUONG

        UNION ALL
        /* FIFO exception: only for parts that enforce FIFO; older stock of the SAME factory part that is not on the line. */
        SELECT l.STT, l.MAHANG, l.PartNo, o.LotNo, NULL, o.SlotId, o.SlotLotId, o.MaterialLotId, NULL, o.Quantity,
               'FIFO_EXCEPTION', N'Còn LOT cũ hơn của cùng mã nhà máy chưa nằm trên dòng giao.'
        FROM #Line l
        JOIN dbo.FVN_ItemFifoConfig f ON f.SiteCode=@SiteCode AND f.PartNo=l.PartNo AND f.EnforceFifo=1
        CROSS APPLY (SELECT MIN(ISNULL(a.ImportDate,'19000101')) AS MinChosen FROM #Alloc a WHERE a.TmpLineId=l.TmpLineId) c
        JOIN dbo.FVN_SlotLot o ON o.SiteCode=@SiteCode AND o.ItemCode=l.PartNo AND o.Quantity>0
                              AND ISNULL(o.ImportDate,'19000101')<c.MinChosen
                              AND NOT EXISTS (SELECT 1 FROM #NeedLot n WHERE n.TmpLineId=l.TmpLineId AND n.LotNo=o.LotNo)
        WHERE c.MinChosen IS NOT NULL
    ) p
    ORDER BY p.STT, CASE p.PlanStatus WHEN 'OK' THEN 0 ELSE 1 END, p.LotNo, p.SlotId;
END;
GO
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='239';
GO
