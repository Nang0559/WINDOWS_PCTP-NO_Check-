/*
 Migration 132: delivery identity on canonical QR + FG-only inventory allocation.
 Prerequisites: 118, 127. SQL Server 2016. Re-runnable.
 Delivery identity is (SiteCode, CustomerNo, DeliveryKind); inventory source is
 SITE -> FG AREA -> WAREHOUSE -> RACK -> SLOT -> LOT.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 57950,N'Migration 132 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='118')
    THROW 57951,N'Phải chạy migration 118 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127')
    THROW 57952,N'Phải chạy migration 127 trước.',1;
GO
IF COL_LENGTH(N'dbo.FVN_DocQrCode',N'CustomerNo') IS NULL
    ALTER TABLE dbo.FVN_DocQrCode ADD CustomerNo nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.FVN_DocQrCode',N'DeliveryKind') IS NULL
    ALTER TABLE dbo.FVN_DocQrCode ADD DeliveryKind varchar(20) NULL;
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
BEGIN
    IF COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'CustomerNo') IS NULL
        ALTER TABLE dbo.FVN_DocQrCodeDb ADD CustomerNo nvarchar(30) NULL;
    IF COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'DeliveryKind') IS NULL
        ALTER TABLE dbo.FVN_DocQrCodeDb ADD DeliveryKind varchar(20) NULL;
END;
GO
/* Backfill only when the old QR uniquely matches a delivery staging row. */
;WITH MatchMain AS
(
    SELECT q.QrRowId,MIN(l.CustomerNo) CustomerNo,MIN(l.DeliveryKind) DeliveryKind,
           COUNT_BIG(*) MatchCount
    FROM dbo.FVN_DocQrCode q
    JOIN dbo.FVN_DeliveryTmpLine l
      ON l.SiteCode=q.SiteCode AND l.STT=q.STTBAN AND l.MAHANG=q.MAHANGHVN
     AND (q.PartNoHvn IS NULL OR l.PartNo=q.PartNoHvn)
    WHERE q.CustomerNo IS NULL OR q.DeliveryKind IS NULL
    GROUP BY q.QrRowId
)
UPDATE q SET CustomerNo=m.CustomerNo,DeliveryKind=m.DeliveryKind
FROM dbo.FVN_DocQrCode q JOIN MatchMain m ON m.QrRowId=q.QrRowId
WHERE m.MatchCount=1;
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
BEGIN
    ;WITH MatchDb AS
    (
        SELECT q.QrRowId,MIN(l.CustomerNo) CustomerNo,MIN(l.DeliveryKind) DeliveryKind,
               COUNT_BIG(*) MatchCount
        FROM dbo.FVN_DocQrCodeDb q
        JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.STT=q.STTBAN AND l.MAHANG=q.MAHANGHVN
         AND (q.PartNoHvn IS NULL OR l.PartNo=q.PartNoHvn)
        WHERE q.CustomerNo IS NULL OR q.DeliveryKind IS NULL
        GROUP BY q.QrRowId
    )
    UPDATE q SET CustomerNo=m.CustomerNo,DeliveryKind=m.DeliveryKind
    FROM dbo.FVN_DocQrCodeDb q JOIN MatchDb m ON m.QrRowId=q.QrRowId
    WHERE m.MatchCount=1;
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DocQrCode') AND name=N'IX_FVN_DocQrCode_DeliveryContext')
    CREATE INDEX IX_FVN_DocQrCode_DeliveryContext
      ON dbo.FVN_DocQrCode(SiteCode,CustomerNo,DeliveryKind,STT)
      INCLUDE(STTBAN,MAHANGHVN,PartNoHvn,PartNoFcc,LOTFCC,SLTEMFCC,KETQUA);
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DocQrCodeDb') AND name=N'IX_FVN_DocQrCodeDb_DeliveryContext')
    CREATE INDEX IX_FVN_DocQrCodeDb_DeliveryContext
      ON dbo.FVN_DocQrCodeDb(SiteCode,CustomerNo,DeliveryKind,STT)
      INCLUDE(STTBAN,MAHANGHVN,PartNoHvn,PartNoFcc,LOTFCC,SLTEMFCC,KETQUA);
GO
/* Upgrade the already-deployed insert procedures without changing their payload contract. */
DECLARE @p sysname,@def nvarchar(max);
DECLARE qr CURSOR LOCAL FAST_FORWARD FOR
SELECT N'dbo.usp_FVN_DocQrCode_Insert' UNION ALL
SELECT N'dbo.usp_FVN_DocQrCodeDb_Insert';
OPEN qr; FETCH NEXT FROM qr INTO @p;
WHILE @@FETCH_STATUS=0
BEGIN
    IF OBJECT_ID(@p,N'P') IS NOT NULL
    BEGIN
        SET @def=OBJECT_DEFINITION(OBJECT_ID(@p,N'P'));
        IF @def IS NULL THROW 57953,N'Không đọc được định nghĩa QR insert procedure.',1;
        IF CHARINDEX(N'@CustomerNo nvarchar(30)',@def)=0 OR CHARINDEX(N'@DeliveryKind varchar(20)',@def)=0
        BEGIN
            SET @def=REPLACE(@def,N'@SiteCode nvarchar(30),',
                N'@SiteCode nvarchar(30),'+CHAR(10)+N'        @CustomerNo nvarchar(30),'+CHAR(10)+N'        @DeliveryKind varchar(20),');
            SET @def=REPLACE(@def,N'IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)',
                N'IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'''') IS NULL OR @DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')'+CHAR(10)+
                N'            THROW 57954, ''CustomerNo/DeliveryKind bắt buộc cho QR giao hàng.'', 1;'+CHAR(10)+
                N'        IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)');
            SET @def=REPLACE(@def,N'SiteCode, LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN,',
                N'SiteCode, CustomerNo, DeliveryKind, LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN,');
            SET @def=REPLACE(@def,N'SiteCode,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,',
                N'SiteCode,CustomerNo,DeliveryKind,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,');
            SET @def=REPLACE(@def,N'@SiteCode, @LOTFCC, @MAHANGFCC, @SLTEMFCC, @LOTHVN, @MAHANGHVN, @SLTEMHVN,',
                N'@SiteCode, @CustomerNo, @DeliveryKind, @LOTFCC, @MAHANGFCC, @SLTEMFCC, @LOTHVN, @MAHANGHVN, @SLTEMHVN,');
            SET @def=REPLACE(@def,N'@SiteCode,@LOTFCC,@MAHANGFCC,@SLTEMFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,',
                N'@SiteCode,@CustomerNo,@DeliveryKind,@LOTFCC,@MAHANGFCC,@SLTEMFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,');
            IF CHARINDEX(N'CustomerNo, DeliveryKind, LOTFCC',@def)=0 AND CHARINDEX(N'CustomerNo,DeliveryKind,LOTFCC',@def)=0
                THROW 57955,N'Không thể nâng cấp QR insert procedure theo mẫu an toàn.',1;
            /* OBJECT_DEFINITION returns CREATE PROCEDURE; execute as ALTER on SQL Server 2016. */
            SET @def=REPLACE(@def,N'CREATE OR ALTER PROCEDURE',N'ALTER PROCEDURE');
            SET @def=REPLACE(@def,N'CREATE PROCEDURE',N'ALTER PROCEDURE');
            SET @def=REPLACE(@def,N'CREATE PROC ',N'ALTER PROC ');
            EXEC sys.sp_executesql @def;
        END;
    END;
    FETCH NEXT FROM qr INTO @p;
END;
CLOSE qr; DEALLOCATE qr;
GO

/* Ensure already-upgraded insert procedures accept every supported delivery kind. */
DECLARE @insertProc sysname,@insertDef nvarchar(max),@insertNew nvarchar(max);
DECLARE insertQr CURSOR LOCAL FAST_FORWARD FOR
SELECT N'dbo.usp_FVN_DocQrCode_Insert' UNION ALL
SELECT N'dbo.usp_FVN_DocQrCodeDb_Insert';
OPEN insertQr; FETCH NEXT FROM insertQr INTO @insertProc;
WHILE @@FETCH_STATUS=0
BEGIN
    IF OBJECT_ID(@insertProc,N'P') IS NOT NULL
    BEGIN
        SET @insertDef=OBJECT_DEFINITION(OBJECT_ID(@insertProc,N'P'));
        IF @insertDef IS NULL THROW 57960,N'Không đọc được QR insert procedure khi cập nhật DeliveryKind.',1;
        SET @insertNew=@insertDef;
        IF CHARINDEX(N'@DeliveryKind NOT IN (''NORMAL'',''SP'')',@insertNew)>0
            SET @insertNew=REPLACE(@insertNew,
                N'@DeliveryKind NOT IN (''NORMAL'',''SP'')',
                N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')');
        ELSE IF CHARINDEX(N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',@insertNew)=0
            AND CHARINDEX(N'@DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',@insertNew)>0
            SET @insertNew=REPLACE(@insertNew,
                N'@DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',
                N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')');
        IF @insertNew<>@insertDef
        BEGIN
            SET @insertNew=REPLACE(@insertNew,N'CREATE OR ALTER PROCEDURE',N'ALTER PROCEDURE');
            SET @insertNew=REPLACE(@insertNew,N'CREATE PROCEDURE',N'ALTER PROCEDURE');
            SET @insertNew=REPLACE(@insertNew,N'CREATE PROC ',N'ALTER PROC ');
            EXEC sys.sp_executesql @insertNew;
        END;
    END;
    FETCH NEXT FROM insertQr INTO @insertProc;
END;
CLOSE insertQr; DEALLOCATE insertQr;
GO

/* Reinstall canonical migration-112 TakeLot with delivery-context filtering in both candidate and atomic claim. */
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

/* Restrict delivery stock planning to active, correctly mapped FG warehouse/rack/slot rows. */
DECLARE @plan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P'));
DECLARE @old nvarchar(1000)=N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0';
DECLARE @new nvarchar(3000)=N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0
        JOIN dbo.FVN_Slot s ON s.SiteCode=sl.SiteCode AND s.SlotId=sl.SlotId AND s.IsActive=1
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1 AND w.AreaCode=''FG''
        JOIN dbo.FVN_Area a ON a.SiteCode=w.SiteCode AND a.AreaCode=w.AreaCode AND a.IsActive=1 AND a.AreaCode=''FG''
        JOIN dbo.FVN_InventoryAreaSlot ia ON ia.SiteCode=s.SiteCode AND ia.SlotId=s.SlotId AND ia.IsActive=1 AND ia.AreaCode=w.AreaCode';
IF @plan IS NULL THROW 57956,N'dbo.usp_FVN_Delivery_ConfirmStockPlan không tồn tại.',1;
IF CHARINDEX(N'ia.AreaCode=w.AreaCode',@plan)=0
BEGIN
    IF CHARINDEX(@old,@plan)=0 THROW 57957,N'Không tìm thấy join SlotLot trong plan; dừng để tránh sửa sai.',1;
    SET @plan=REPLACE(@plan,@old,@new);
    IF LEFT(LTRIM(@plan),6)=N'CREATE'
        SET @plan=STUFF(@plan,CHARINDEX(N'CREATE',@plan),6,N'ALTER');
    EXEC sys.sp_executesql @plan;
END;
GO
/* Do not record 132 unless every required procedure has the new contract. */
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P')) NOT LIKE N'%@CustomerNo nvarchar(30)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P')) NOT LIKE N'%@DeliveryKind varchar(20)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P')) NOT LIKE N'%@CustomerNo nvarchar(30)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P')) NOT LIKE N'%@DeliveryKind varchar(20)%'
    THROW 57961,N'Migration 132 chưa nâng cấp đủ QR insert procedure.',1;
DECLARE @verifyTake nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLot',N'P'));
IF @verifyTake IS NULL
   OR (LEN(@verifyTake)-LEN(REPLACE(@verifyTake,N'CustomerNo=@customer',N'')))/LEN(N'CustomerNo=@customer')<2
   OR (LEN(@verifyTake)-LEN(REPLACE(@verifyTake,N'DeliveryKind=@kind',N'')))/LEN(N'DeliveryKind=@kind')<2
    THROW 57962,N'Migration 132 chưa nâng cấp TakeLot theo customer/delivery session.',1;
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P')) NOT LIKE N'%ia.AreaCode=w.AreaCode%'
    THROW 57963,N'Migration 132 chưa nâng cấp ConfirmStockPlan theo FG location.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='132')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('132',N'Delivery QR identity scope and FG warehouse/rack/slot allocation');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='132';
GO
