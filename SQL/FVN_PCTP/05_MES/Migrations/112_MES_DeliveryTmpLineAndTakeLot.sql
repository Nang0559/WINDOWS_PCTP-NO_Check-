/*
 Migration 112: site-scoped delivery staging table and dbo.usp_FVN_Delivery_TakeLot.
 Prerequisites: 106 (MES.fn_FVN_DeliveryPartCheck) and 110.
 Replaces Usp_Qrcode_Take_Lot2405 for the FVN_PCTP database:
   - staging lines live in dbo.FVN_DeliveryTmpLine (SiteCode + DeliveryKind), not in configurable TMP table names;
   - QR rows come from dbo.FVN_DocQrCode (@QrStream='MAIN') or dbo.FVN_DocQrCodeDb (@QrStream='DB'), always filtered by SiteCode;
   - every claimed QR row must carry a PartNoFcc that MES.fn_FVN_DeliveryPartCheck returns as MATCH for the line's customer part;
   - one delivery line is fulfilled by exactly one factory PartNo (variants are never mixed);
   - a QR row whose PartNoFcc is NULL is not claimable (fail closed, never guessed).
 The legacy exact-sum QR selection (subset-sum) and the LOT payload decomposition are preserved.
 This procedure does not post inventory; ConfirmStock remains the only stock-posting boundary.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 52120, 'Migration 112 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='110')
    THROW 52121, 'Migration 110 must be applied before migration 112.', 1;
IF OBJECT_ID(N'MES.fn_FVN_DeliveryPartCheck',N'IF') IS NULL
    THROW 52122, 'Migration 106 (MES.fn_FVN_DeliveryPartCheck) must be applied before migration 112.', 1;
GO
IF OBJECT_ID(N'dbo.FVN_DeliveryTmpLine',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryTmpLine
    (
        TmpLineId     bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryTmpLine PRIMARY KEY,
        SiteCode      nvarchar(30)  NOT NULL,
        DeliveryKind  varchar(20)   NOT NULL,            -- NORMAL / SP / DB / CUSTOMER
        CustomerNo    nvarchar(30)  NOT NULL,
        STT           int           NOT NULL,
        CUA           nvarchar(50)  NULL,
        TRUYEN        nvarchar(50)  NULL,
        MAHANG        nvarchar(100) NOT NULL,            -- CUSTOMER part code
        TENHANG       nvarchar(100) NULL,
        LOT           nvarchar(1000) NULL,
        DV            nvarchar(50)  NULL,
        SOLUONG       int           NOT NULL,
        NGAYGIAO      smalldatetime NULL,
        GIOGIAO       nvarchar(50)  NULL,
        [STATUS]      nvarchar(50)  NULL,
        TTPHIEU       nvarchar(50)  NULL,
        NHAMAY        varchar(50)   NULL,
        ADDNM         int           NULL,
        HOP           int           NULL,
        STATUSDOC     nvarchar(50)  NULL,
        Note          nvarchar(250) NULL,
        PO_NO         nvarchar(200) NULL,
        PO_ITEM       nvarchar(200) NULL,
        GEAR          nvarchar(50)  NULL,
        CatalogNo     nvarchar(100) NULL,
        PartNo        nvarchar(100) NULL,                -- ACTUAL factory part, set by TakeLot
        CreatedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_DeliveryTmpLine_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT FK_FVN_DeliveryTmpLine_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_DeliveryTmpLine_Kind CHECK (DeliveryKind IN ('NORMAL','SP','DB','CUSTOMER')),
        CONSTRAINT CK_FVN_DeliveryTmpLine_Qty  CHECK (SOLUONG>0),
        CONSTRAINT UQ_FVN_DeliveryTmpLine_Line UNIQUE (SiteCode,DeliveryKind,CustomerNo,STT)
    );
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLot',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_TakeLot AS RETURN 0;');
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
          WHERE SiteCode=@site AND MAHANGFCC=@ma AND ISNULL(KETQUA,N'''')<>N''DG'' AND ISNULL(SLTEMFCC,0)>0
            AND NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(LOTFCC,CHAR(13),N''''),CHAR(10),N''''),CHAR(9),N''''))),N'''') IS NOT NULL;';
        EXEC sys.sp_executesql @sql, N'@site nvarchar(30),@ma nvarchar(100)', @SiteCode, @CustomerPartNo;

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
          WHERE q.SiteCode=@site AND ISNULL(q.KETQUA,N'''')<>N''DG'';
          SET @n=@@ROWCOUNT;';
        EXEC sys.sp_executesql @sql, N'@stt int,@site nvarchar(30),@n int OUTPUT', @STT, @SiteCode, @affected OUTPUT;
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
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='112')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('112',N'Site-scoped delivery staging table and usp_FVN_Delivery_TakeLot (part-code gated, one factory PartNo per line)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='112';
GO
