USE [B7R2_FCC]
GO
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/*
    FIX "String or binary data would be truncated" khi bam Hoan thanh:
    - #QRData.LOTFCC la nvarchar(56) nhung DOCQRCODE.LOTFCC la nvarchar(1000).
      Dong QR co LOTFCC da la lot ghep (vd: LOT1-32,LOT2-55,LOT3-13 ~ 71 ky tu) => INSERT #QRData bi cat => loi 8152.
    - Mo rong dong bo: #QRData.LOTFCC, @qrLot, @token, @lotPart, @_MaFCC / @ma.
      Bien nvarchar(56)/(30) chi cat NGAM (khong bao loi) nen neu de nguyen se lam sai lot ma khong ai biet.
*/
ALTER PROC [dbo].[Usp_Qrcode_Take_Lot2405]
    @_MaFCC NVARCHAR(100)=N'',
    @_STTP INT=0,
    @_DeM INT=0,
    @_SLGIAO INT=0,
    @DOCQRTABLE NVARCHAR(128)=N'DOCQRCODE',
    @TMPTABLE NVARCHAR(128)=N'TMPPHIEUGIAOHANG'
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 IF @DOCQRTABLE IS NULL OR @DOCQRTABLE NOT IN(N'DOCQRCODE',N'DOCQRCODE_SP',N'DOCQRCODE_DB',N'DOCQRCODE_100003')
  THROW 51101,N'Tên bảng DOCQRTABLE không hợp lệ.',1;
 IF @TMPTABLE IS NULL OR @TMPTABLE NOT IN(N'TMPPHIEUGIAOHANG',N'TMPPHIEUGIAOHANG_SP',N'TMPPHIEUGIAOHANGDB',N'TMPPHIEUGIAOHANG_100003')
  THROW 51102,N'Tên bảng TMPTABLE không hợp lệ.',1;
 IF NULLIF(LTRIM(RTRIM(@_MaFCC)),N'') IS NULL OR @_STTP<=0 OR @_SLGIAO<=0
  THROW 51103,N'Thông tin mã hàng, STT hoặc số lượng giao không hợp lệ.',1;

 DECLARE @OwnTran bit=0,@Savepoint bit=0,@sql nvarchar(max),
         @chosenCount int=0,@affected int=0;
 BEGIN TRY
  IF @@TRANCOUNT=0
  BEGIN
   BEGIN TRANSACTION;
   SET @OwnTran=1;
  END
  ELSE
  BEGIN
   SAVE TRANSACTION PctpTakeLot2405;
   SET @Savepoint=1;
  END;

  SET @sql=N'
   IF NOT EXISTS(SELECT 1 FROM dbo.'+QUOTENAME(@TMPTABLE)+N' WITH(UPDLOCK,HOLDLOCK)
    WHERE STT=@stt AND MAHANG=@ma AND SOLUONG=@qty AND ISNULL(LOT,N'''')=N'''')
    THROW 51104,N''Dòng phiếu không còn hợp lệ hoặc đã được xử lý.'',1;';
  EXEC sys.sp_executesql @sql,N'@stt int,@ma nvarchar(100),@qty int',@_STTP,@_MaFCC,@_SLGIAO;

  -- FIX: LOTFCC nvarchar(56) -> nvarchar(1000) cho khop DOCQRCODE.LOTFCC
  CREATE TABLE #QRData(STT int NOT NULL PRIMARY KEY,LOTFCC nvarchar(1000),SLTEMFCC int NOT NULL,SLTEMHVN int NOT NULL);
  SET @sql=N'INSERT #QRData(STT,LOTFCC,SLTEMFCC,SLTEMHVN)
   SELECT STT,LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(LOTFCC,CHAR(13),N''''),CHAR(10),N''''),CHAR(9),N''''))),
          ISNULL(SLTEMFCC,0),ISNULL(SLTEMHVN,0)
   FROM dbo.'+QUOTENAME(@DOCQRTABLE)+N' WITH(UPDLOCK,HOLDLOCK)
   WHERE MAHANGFCC=@ma AND ISNULL(KETQUA,N'''')<>N''DG'' AND ISNULL(SLTEMFCC,0)>0
     AND NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(LOTFCC,CHAR(13),N''''),CHAR(10),N''''),CHAR(9),N''''))),N'''') IS NOT NULL;';
  EXEC sys.sp_executesql @sql,N'@ma nvarchar(100)',@_MaFCC;

  -- FIFO LUÔN BẬT (không phụ thuộc "Cấu hình FIFO"). Khóa giống migration 239 / PhieuCurrentQrFifoValidationRepository:
  -- ngày LOT (6 ký tự), ca (ký tự 12: 0<1<2<3), khóa LOT, STT tem. Lấy tem từ cũ đến mới, KHÔNG bỏ qua tem cũ.
  -- Tem cũ nhất không vừa số còn cần (tem 60, dòng cần 50) => chặn (51109), phải tách tem rồi quét lại.
  CREATE TABLE #Fifo(STT int NOT NULL PRIMARY KEY,Qty int NOT NULL,OldLot nvarchar(1000) NULL,Seq int NOT NULL,Cum bigint NOT NULL);
  ;WITH k AS
  (
   SELECT q.STT,q.SLTEMFCC AS Qty,x.OldLot
   FROM #QRData q
   CROSS APPLY(SELECT CASE WHEN CHARINDEX(N',',q.LOTFCC)>0 THEN LTRIM(RTRIM(LEFT(q.LOTFCC,CHARINDEX(N',',q.LOTFCC)-1))) ELSE q.LOTFCC END AS Tok) t
   CROSS APPLY(SELECT CASE WHEN CHARINDEX(N',',q.LOTFCC)>0 AND CHARINDEX(N'-',t.Tok)>1
                           THEN LEFT(t.Tok,LEN(t.Tok)-CHARINDEX(N'-',REVERSE(t.Tok))) ELSE t.Tok END AS OldLot) x
  ),
  o AS(SELECT k.*,CASE WHEN LEN(k.OldLot)>=20 THEN LEFT(k.OldLot,20) ELSE LEFT(k.OldLot,13) END AS LotKey FROM k),
  r AS(SELECT o.*,LEFT(o.LotKey,6) AS LotDate,
              CASE SUBSTRING(o.LotKey,12,1) WHEN N'0' THEN 0 WHEN N'1' THEN 1 WHEN N'2' THEN 2 WHEN N'3' THEN 3 ELSE 9 END AS ShiftRank FROM o),
  s AS(SELECT r.STT,r.Qty,r.OldLot,
              ROW_NUMBER() OVER(ORDER BY r.LotDate,r.ShiftRank,r.LotKey,r.STT) AS Seq,
              SUM(CONVERT(bigint,r.Qty)) OVER(ORDER BY r.LotDate,r.ShiftRank,r.LotKey,r.STT ROWS UNBOUNDED PRECEDING) AS Cum FROM r)
  INSERT #Fifo(STT,Qty,OldLot,Seq,Cum) SELECT STT,Qty,OldLot,Seq,Cum FROM s;

  DECLARE @hitSeq int,@hitCum bigint,@hitQty int,@hitLot nvarchar(1000);
  SELECT TOP(1) @hitSeq=Seq,@hitCum=Cum,@hitQty=Qty,@hitLot=OldLot FROM #Fifo WHERE Cum>=@_SLGIAO ORDER BY Seq;
  IF @hitSeq IS NOT NULL AND @hitCum<>@_SLGIAO
  BEGIN
   DECLARE @blockMsg nvarchar(2048)=CONCAT(N'FIFO: tem cũ nhất còn lại LOT ',RTRIM(@hitLot),N' có ',@hitQty,
    N', lớn hơn số còn cần ',@_SLGIAO-(@hitCum-@hitQty),N' của dòng STT ',@_STTP,
    N'. Không được bỏ qua tem cũ để lấy tem mới: hãy TÁCH tem này (form IN TÁCH LOT) để có tem đúng ',
    @_SLGIAO-(@hitCum-@hitQty),N' rồi quét lại.');
   THROW 51109,@blockMsg,1;
  END;
  IF @hitSeq IS NULL
  BEGIN
   IF @OwnTran=1 COMMIT TRANSACTION;
   SELECT CAST(NULL AS nvarchar(56)) AS LOTFCC,CAST(0 AS int) AS FCC,CAST(0 AS int) AS HVN WHERE 1=0;
   RETURN;
  END;

  CREATE TABLE #Chosen(STT int NOT NULL PRIMARY KEY);
  INSERT #Chosen(STT) SELECT STT FROM #Fifo WHERE Seq<=@hitSeq;
  SELECT @chosenCount=COUNT(*) FROM #Chosen;
  IF @chosenCount=0 THROW 51105,N'Danh sách QR phân bổ rỗng.',1;

  SELECT TOP 0 LOTFCC,SLTEMFCC,SLTEMHVN INTO #CtTmp FROM dbo.DOCQRCODE;
  -- FIX: @token nvarchar(56) -> (1000), @lotPart nvarchar(30) -> (100): tranh cat ngam
  DECLARE @lot nvarchar(1000),@fcc int,@hvn int,@pos int,@next int,@token nvarchar(1000),
          @hyphen int,@lotPart nvarchar(100),@qtyPart int,@tagSum bigint;
  DECLARE ChosenCursor CURSOR LOCAL FAST_FORWARD FOR
   SELECT q.LOTFCC,q.SLTEMFCC,q.SLTEMHVN FROM #QRData q JOIN #Chosen c ON c.STT=q.STT ORDER BY q.STT;
  OPEN ChosenCursor;
  FETCH NEXT FROM ChosenCursor INTO @lot,@fcc,@hvn;
  WHILE @@FETCH_STATUS=0
  BEGIN
   IF CHARINDEX(N',',ISNULL(@lot,N''))>0
   BEGIN
    SET @pos=1; SET @tagSum=0;
    WHILE @pos<=LEN(ISNULL(@lot,N''))
    BEGIN
     SET @next=CHARINDEX(N',',@lot,@pos); IF @next=0 SET @next=LEN(@lot)+1;
     SET @token=LTRIM(RTRIM(SUBSTRING(@lot,@pos,@next-@pos)));
     SET @hyphen=CHARINDEX(N'-',@token);
     -- Không bỏ qua âm thầm token hỏng hoặc số lẻ.
     IF @token<>N'' AND (@hyphen<=1 OR @hyphen>=LEN(@token)
         OR ISNULL(TRY_CONVERT(int,SUBSTRING(@token,@hyphen+1,20)),0)<=0)
       THROW 51110,N'QTY_MISMATCH: thành phần LOT trong QR không đúng dạng LOT-SL (số nguyên dương).',1;
     IF @hyphen>1 AND @hyphen<LEN(@token)
     BEGIN
      SET @lotPart=LEFT(@token,@hyphen-1);
      SET @qtyPart=TRY_CONVERT(int,SUBSTRING(@token,@hyphen+1,20));
      IF @qtyPart>0
      BEGIN
       SET @tagSum+=@qtyPart;
       IF EXISTS(SELECT 1 FROM #CtTmp WHERE LOTFCC=@lotPart)
        UPDATE #CtTmp SET SLTEMFCC=SLTEMFCC+@qtyPart,SLTEMHVN=SLTEMHVN+@qtyPart WHERE LOTFCC=@lotPart;
       ELSE INSERT #CtTmp(LOTFCC,SLTEMFCC,SLTEMHVN) VALUES(@lotPart,@qtyPart,@qtyPart);
      END;
     END;
     SET @pos=@next+1;
    END;
    IF @tagSum<>ISNULL(@fcc,0)
      THROW 51111,N'QTY_MISMATCH: tổng LOT trong QR khác số lượng của chính tem đó.',1;
   END
   ELSE
   BEGIN
    IF EXISTS(SELECT 1 FROM #CtTmp WHERE LOTFCC=RTRIM(@lot))
     UPDATE #CtTmp SET SLTEMFCC=SLTEMFCC+@fcc,SLTEMHVN=SLTEMHVN+@hvn WHERE LOTFCC=RTRIM(@lot);
    ELSE INSERT #CtTmp(LOTFCC,SLTEMFCC,SLTEMHVN) VALUES(RTRIM(@lot),@fcc,@hvn);
   END;
   FETCH NEXT FROM ChosenCursor INTO @lot,@fcc,@hvn;
  END;
  CLOSE ChosenCursor; DEALLOCATE ChosenCursor;

  -- LOT payload must reconcile to the same exact quantity before any QR is marked DG.
  DECLARE @LotTotal bigint;
  SELECT @LotTotal=SUM(CONVERT(bigint,SLTEMFCC)) FROM #CtTmp;
  IF @LotTotal IS NULL OR @LotTotal<>CONVERT(bigint,@_SLGIAO)
   THROW 51108,N'Tổng số lượng LOT sau khi phân rã không khớp số lượng dòng phiếu; hủy cấp phát.',1;

  SET @sql=N'UPDATE q SET KETQUA=N''DG'',STTBAN=@stt,GIO=@stt
    FROM dbo.'+QUOTENAME(@DOCQRTABLE)+N' q JOIN #Chosen c ON c.STT=q.STT
    WHERE q.MAHANGFCC=@ma AND ISNULL(q.KETQUA,N'''')<>N''DG'';
    SET @n=@@ROWCOUNT;';
  EXEC sys.sp_executesql @sql,N'@stt int,@ma nvarchar(100),@n int OUTPUT',@_STTP,@_MaFCC,@affected OUTPUT;
  IF @affected<>@chosenCount
  BEGIN
   DECLARE @claimError nvarchar(2048)=CONCAT(N'QR đã bị tiến trình khác nhận; expected=',@chosenCount,N', actual=',@affected,N'.');
   THROW 51106,@claimError,1;
  END;

  SET @sql=N'UPDATE dbo.'+QUOTENAME(@TMPTABLE)+N'
    SET TTPHIEU=N''Đã Thống Kê QR'',STATUSDOC=N''OK''
    WHERE STT=@stt AND MAHANG=@ma AND SOLUONG=@qty AND ISNULL(LOT,N'''')=N'''';
    SELECT @n=@@ROWCOUNT;';
  SET @affected=0;
  EXEC sys.sp_executesql @sql,N'@stt int,@ma nvarchar(100),@qty int,@n int OUTPUT',@_STTP,@_MaFCC,@_SLGIAO,@affected OUTPUT;
  IF @affected<>1 THROW 51107,N'Dòng phiếu thay đổi trong lúc cấp phát; hủy toàn bộ.',1;

  SELECT LOTFCC,SUM(SLTEMFCC) AS FCC,SUM(SLTEMHVN) AS HVN FROM #CtTmp GROUP BY LOTFCC ORDER BY LOTFCC;
  IF @OwnTran=1 COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF CURSOR_STATUS('local','ChosenCursor')>=0 BEGIN CLOSE ChosenCursor; DEALLOCATE ChosenCursor; END;
  IF @OwnTran=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
  ELSE IF @Savepoint=1 AND XACT_STATE()=1 ROLLBACK TRANSACTION PctpTakeLot2405;
  THROW;
 END CATCH;
END
GO