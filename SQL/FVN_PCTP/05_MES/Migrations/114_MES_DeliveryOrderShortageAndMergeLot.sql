/*
 Migration 114: canonical delivery QR read/merge procedures.
 Prerequisites: 016 (order snapshots), 020 (FVN_DocQrCode), 112 (FVN_DeliveryTmpLine).
 These procedures only read order/QR data or write the MES delivery staging row.
 They never post stock and never write STOCKTP / SlotLot.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 52160,'Migration 114 may run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='112')
    THROW 52161,'Migration 112 must be applied before migration 114.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='016')
    THROW 52162,'Migration 016 order snapshots must be applied before migration 114.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='020')
    THROW 52189,'Migration 020 canonical QR streams must be applied before migration 114.',1;
IF OBJECT_ID(N'dbo.FVN_DeliveryTmpLine',N'U') IS NULL
    THROW 52163,'dbo.FVN_DeliveryTmpLine is missing.',1;
GO
IF OBJECT_ID(N'dbo.FVN_DocQrCode',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NULL
    THROW 52187,'Apply migration 020; both canonical QR streams are required.',1;
IF COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'SOPHIEU') IS NULL
   OR COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'CreatedAtUtc') IS NULL
   OR COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'TGLUU') IS NULL
    THROW 52188,'The DB QR stream is not aligned to the canonical QR schema; apply migration 020.',1;
GO

/* Order document read model: no dynamic caller table, no legacy DOCQR tables. */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_LoadOrderDocQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_LoadOrderDocQr AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_LoadOrderDocQr
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryDate date=NULL,
    @DeliveryKind varchar(20)='NORMAL'
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliveryKind NOT IN ('NORMAL','SP')
        THROW 52164,N'DeliveryKind chỉ hỗ trợ NORMAL hoặc SP trong nguồn IFS snapshot.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52165,N'Site không hoạt động.',1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
        THROW 52166,N'Thiếu CustomerNo.',1;

    DECLARE @table sysname=CASE @DeliveryKind WHEN 'SP' THEN N'FVN_IFSPHIEUGIAOHANG_SP' ELSE N'FVN_IFSPHIEUGIAOHANG' END;
    DECLARE @sql nvarchar(max)=N'
      SELECT s.SnapshotRowId,s.STT,s.CUSTOMER_NO,s.CUA,s.TRUYEN,s.MAHANG,
             s.PartNo,s.CATALOG_NO,s.TENHANG,s.SOLUONG,s.DV,s.NGAYGIAO,
             s.GIOGIAO,s.GIOGIAOFCC,s.NHAMAY,s.ORDER_NO,s.PO_NO,s.PO_ITEM,
             s.HOP,s.STATUS,s.STATUSDOC,s.TTPHIEU,s.NOTE,s.LOT,s.KGX AS IFS_KGX,s.SourceBatchId,
             ISNULL(q.QrQty,0) AS ScannedQrQty,
             CASE WHEN ISNULL(s.SOLUONG,0)>ISNULL(q.QrQty,0)
                  THEN CONVERT(decimal(18,4),ISNULL(s.SOLUONG,0)-ISNULL(q.QrQty,0))
                  ELSE CONVERT(decimal(18,4),0) END AS ShortageQty
      FROM dbo.'+QUOTENAME(@table)+N' s
      OUTER APPLY
      (
          SELECT SUM(CONVERT(decimal(18,4),ISNULL(d.SLTEMFCC,0))) AS QrQty
          FROM dbo.FVN_DocQrCode d
          WHERE d.SiteCode=s.SiteCode AND d.MAHANGFCC=s.MAHANG
            AND ISNULL(d.KETQUA,N'''')<>N''DG''
            AND (d.PartNoFcc=s.PartNo OR (d.PartNoFcc IS NULL AND s.PartNo IS NULL))
      ) q
      WHERE s.SiteCode=@site AND s.CUSTOMER_NO=@customer
        AND (@date IS NULL OR TRY_CONVERT(date,s.NGAYGIAO,103)=@date
                         OR TRY_CONVERT(date,s.NGAYGIAO,23)=@date)
      ORDER BY s.NGAYGIAO,s.GIOGIAO,s.ORDER_NO,s.PO_NO,s.PO_ITEM,s.SnapshotRowId;';
    EXEC sys.sp_executesql @sql,
        N'@site nvarchar(30),@customer nvarchar(30),@date date',
        @SiteCode,@CustomerNo,@DeliveryDate;
END;
GO

/* Stage IFS order snapshot rows into the canonical delivery session.
   Completed session rows may be recycled; any pending/unconfirmed session blocks reload. */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_StageOrderDocQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_StageOrderDocQr AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_StageOrderDocQr
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryDate date=NULL,
    @DeliveryKind varchar(20)='NORMAL'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliveryKind NOT IN ('NORMAL','SP')
        THROW 52180,N'DeliveryKind chỉ hỗ trợ NORMAL hoặc SP từ IFS snapshot.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52181,N'Site không hoạt động.',1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
        THROW 52182,N'Thiếu CustomerNo.',1;

    DECLARE @table sysname=CASE @DeliveryKind WHEN 'SP' THEN N'FVN_IFSPHIEUGIAOHANG_SP' ELSE N'FVN_IFSPHIEUGIAOHANG' END;
    DECLARE @sql nvarchar(max)=N'
      SELECT SnapshotRowId,CUA,TRUYEN,MAHANG,TENHANG,SOLUONG,DV,NGAYGIAO,GIOGIAO,
             NHAMAY,GIOGIAOFCC,ADDNM,HOP,STATUS,STATUSDOC,NOTE,PO_NO,PO_ITEM,CATALOG_NO
      INTO #OrderRows
      FROM dbo.'+QUOTENAME(@table)+N'
      WHERE SiteCode=@site AND CUSTOMER_NO=@customer
        AND (@date IS NULL OR TRY_CONVERT(date,NGAYGIAO,103)=@date
                         OR TRY_CONVERT(date,NGAYGIAO,23)=@date);

      IF NOT EXISTS(SELECT 1 FROM #OrderRows)
          THROW 52183,N'Không có dòng đơn giao trong IFS snapshot theo Site/Customer/Date đã chọn.',1;
      IF EXISTS(SELECT 1 FROM #OrderRows
                WHERE SOLUONG IS NULL OR SOLUONG<=0 OR SOLUONG<>CONVERT(decimal(18,4),TRY_CONVERT(int,SOLUONG))
                   OR TRY_CONVERT(int,SOLUONG) IS NULL)
          THROW 52184,N'Số lượng IFS phải là số nguyên dương theo đơn vị kho; cần xử lý quy đổi trước khi nạp.',1;
      IF EXISTS(SELECT 1 FROM #OrderRows
                WHERE LEN(ISNULL(CUA,N''))>50 OR LEN(ISNULL(TRUYEN,N''))>50
                   OR LEN(ISNULL(MAHANG,N''))>100 OR LEN(ISNULL(TENHANG,N''))>100
                   OR LEN(ISNULL(DV,N''))>50 OR LEN(ISNULL(GIOGIAO,N''))>50
                   OR LEN(ISNULL(NHAMAY,N''))>50 OR LEN(ISNULL(GIOGIAOFCC,N''))>50
                   OR LEN(ISNULL(NOTE,N''))>250 OR LEN(ISNULL(PO_NO,N''))>200
                   OR LEN(ISNULL(PO_ITEM,N''))>200 OR LEN(ISNULL(CATALOG_NO,N''))>100
                   OR LEN(ISNULL(KGX,N''))>50
                   OR (NULLIF(LTRIM(RTRIM(ADDNM)),N'''') IS NOT NULL AND TRY_CONVERT(int,ADDNM) IS NULL)
                   OR (NULLIF(LTRIM(RTRIM(HOP)),N'''') IS NOT NULL AND TRY_CONVERT(int,HOP) IS NULL))
                   OR (NULLIF(LTRIM(RTRIM(KGX)),N'''') IS NOT NULL AND TRY_CONVERT(int,KGX) IS NULL))
          THROW 52198,N'IFS snapshot có trường vượt độ dài staging hoặc ADDNM/HOP/KGX không hợp lệ; không nạp dữ liệu bị cắt.',1;

      BEGIN TRY
          BEGIN TRANSACTION;
          IF EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine WITH (UPDLOCK,HOLDLOCK)
                    WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
                      AND ISNULL(STATUS,N''NG'')<>N''OK'')
              THROW 52185,N'Phiên giao hàng cũ còn dòng chưa xác nhận; không ghi đè dữ liệu đang quét.',1;

          DELETE dbo.FVN_DeliveryTmpLine
          WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
            AND ISNULL(STATUS,N''NG'')=N''OK'';

          INSERT dbo.FVN_DeliveryTmpLine
              (SiteCode,DeliveryKind,CustomerNo,STT,CUA,TRUYEN,MAHANG,TENHANG,SOLUONG,DV,
               NGAYGIAO,GIOGIAO,STATUS,TTPHIEU,NHAMAY,GIOGIAOFCC,ADDNM,HOP,STATUSDOC,Note,
               PO_NO,PO_ITEM,GEAR,CatalogNo,PartNo)
          SELECT @site,@kind,@customer,
                 CONVERT(int,ROW_NUMBER() OVER(ORDER BY SnapshotRowId)),
                 CUA,TRUYEN,MAHANG,TENHANG,CONVERT(int,SOLUONG),DV,
                 COALESCE(TRY_CONVERT(smalldatetime,NGAYGIAO,103),TRY_CONVERT(smalldatetime,NGAYGIAO,23)),
                 GIOGIAO,N''NG'',N''Chờ QR'',NHAMAY,GIOGIAOFCC,
                 TRY_CONVERT(int,ADDNM),TRY_CONVERT(int,HOP),N''NG'',NOTE,PO_NO,PO_ITEM,NULL,CATALOG_NO,NULL
          FROM #OrderRows
          WHERE NULLIF(LTRIM(RTRIM(MAHANG)),N'''') IS NOT NULL;
          IF @@ROWCOUNT=0 THROW 52186,N'Không có dòng có CustomerPartNo hợp lệ để nạp.',1;
          COMMIT TRANSACTION;
      END TRY
      BEGIN CATCH
          IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
          THROW;
      END CATCH;

      SELECT TmpLineId,STT,MAHANG,PartNo,TENHANG,SOLUONG,STATUS,STATUSDOC,PO_NO,PO_ITEM
      FROM dbo.FVN_DeliveryTmpLine
      WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
      ORDER BY STT;';
    EXEC sys.sp_executesql @sql,
        N'@site nvarchar(30),@customer nvarchar(30),@date date,@kind varchar(20)',
        @SiteCode,@CustomerNo,@DeliveryDate,@DeliveryKind;
END;
GO

/* Shortage view for the canonical staged delivery document. */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_LoadShortage',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_LoadShortage AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_LoadShortage
    @SiteCode nvarchar(30),
    @DeliveryKind varchar(20),
    @CustomerNo nvarchar(30),
    @QrStream varchar(10)='MAIN'
AS
BEGIN
    SET NOCOUNT ON;
    IF @QrStream NOT IN ('MAIN','DB') THROW 52167,N'QrStream không hợp lệ (MAIN/DB).',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52168,N'Site không hoạt động.',1;
    IF OBJECT_ID(N'dbo.FVN_DeliveryTmpLine',N'U') IS NULL
        THROW 52169,N'Không có bảng staging giao hàng.',1;

    DECLARE @qrTable sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      SELECT l.TmpLineId,l.STT,l.MAHANG,l.PartNo,l.TENHANG,l.SOLUONG,l.DV,
             l.NGAYGIAO,l.GIOGIAO,l.PO_NO,l.PO_ITEM,l.LOT,l.STATUS,l.STATUSDOC,
             ISNULL(q.ScannedQty,0) AS ScannedQty,
             CONVERT(int,CASE WHEN l.SOLUONG>ISNULL(q.ScannedQty,0)
                             THEN l.SOLUONG-ISNULL(q.ScannedQty,0) ELSE 0 END) AS ShortageQty,
             CASE WHEN l.SOLUONG>ISNULL(q.ScannedQty,0) THEN N''SHORT'' ELSE N''READY'' END AS ScanStatus
      FROM dbo.FVN_DeliveryTmpLine l
      OUTER APPLY
      (
          SELECT SUM(CONVERT(int,ISNULL(d.SLTEMFCC,0))) AS ScannedQty
          FROM dbo.'+QUOTENAME(@qrTable)+N' d
          WHERE d.SiteCode=l.SiteCode AND d.MAHANGFCC=l.MAHANG
            AND ISNULL(d.KETQUA,N'''')=N''DG'' AND d.STTBAN=l.STT
            AND (l.PartNo IS NULL OR d.PartNoFcc=l.PartNo)
      ) q
      WHERE l.SiteCode=@site AND l.DeliveryKind=@kind AND l.CustomerNo=@customer
        AND ISNULL(l.STATUS,N''NG'')<>N''OK''
        AND l.SOLUONG>ISNULL(q.ScannedQty,0)
      ORDER BY l.STT;';
    EXEC sys.sp_executesql @sql,
        N'@site nvarchar(30),@kind varchar(20),@customer nvarchar(30)',
        @SiteCode,@DeliveryKind,@CustomerNo;
END;
GO

/* Consolidate the QR LOT payload (including pre-merged LOT1-qty,LOT2-qty)
   onto exactly one canonical staging line. This is not an inventory posting. */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_MergeLot',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_MergeLot AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_MergeLot
    @SiteCode nvarchar(30),
    @DeliveryKind varchar(20),
    @CustomerNo nvarchar(30),
    @CustomerPartNo nvarchar(100),
    @STT int,
    @QrStream varchar(10)='MAIN'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @QrStream NOT IN ('MAIN','DB') THROW 52170,N'QrStream không hợp lệ (MAIN/DB).',1;
    IF @STT<=0 OR NULLIF(LTRIM(RTRIM(@CustomerPartNo)),N'') IS NULL
        THROW 52171,N'STT hoặc mã khách hàng không hợp lệ.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52172,N'Site không hoạt động.',1;

    DECLARE @qrTable sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @partNo nvarchar(100),@deliveryQty int,@mergedLot nvarchar(1000);
    SELECT @partNo=PartNo,@deliveryQty=SOLUONG
    FROM dbo.FVN_DeliveryTmpLine WITH (UPDLOCK,HOLDLOCK)
    WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
      AND STT=@STT AND MAHANG=@CustomerPartNo AND NULLIF(LOT,N'') IS NULL;
    IF @deliveryQty IS NULL
        THROW 52173,N'Dòng staging không tồn tại, đã có LOT hoặc đã thay đổi.',1;

    CREATE TABLE #LotQty(LOT nvarchar(500) NOT NULL PRIMARY KEY,Qty int NOT NULL CHECK(Qty>0));
    DECLARE @raw nvarchar(1000),@qrQty int,@pos int,@next int,@token nvarchar(1000),
            @hyphen int,@lot nvarchar(500),@qty int,@tokenCount int;
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
      SELECT LOTFCC,CONVERT(int,ISNULL(SLTEMFCC,0))
      FROM dbo.FVN_DocQrCode WITH (UPDLOCK,HOLDLOCK)
      WHERE @QrStream='MAIN' AND SiteCode=@SiteCode AND MAHANGFCC=@CustomerPartNo
        AND STTBAN=@STT AND KETQUA=N'DG' AND (@partNo IS NULL OR PartNoFcc=@partNo)
      UNION ALL
      SELECT LOTFCC,CONVERT(int,ISNULL(SLTEMFCC,0))
      FROM dbo.FVN_DocQrCodeDb WITH (UPDLOCK,HOLDLOCK)
      WHERE @QrStream='DB' AND SiteCode=@SiteCode AND MAHANGFCC=@CustomerPartNo
        AND STTBAN=@STT AND KETQUA=N'DG' AND (@partNo IS NULL OR PartNoFcc=@partNo);
    OPEN cur;
    FETCH NEXT FROM cur INTO @raw,@qrQty;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @raw=LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@raw,N''),CHAR(13),N''),CHAR(10),N''),CHAR(9),N'')));
        IF @raw=N'' OR @qrQty<=0 THROW 52174,N'QR đã claim có LOT hoặc số lượng không hợp lệ.',1;
        SET @pos=1; SET @tokenCount=0;
        WHILE @pos<=LEN(@raw)
        BEGIN
            SET @next=CHARINDEX(N',',@raw,@pos); IF @next=0 SET @next=LEN(@raw)+1;
            SET @token=LTRIM(RTRIM(SUBSTRING(@raw,@pos,@next-@pos)));
            IF @token<>N''
            BEGIN
                SET @tokenCount+=1;
                SET @hyphen=LEN(@token)-CHARINDEX(N'-',REVERSE(@token))+1;
                IF @hyphen>1 AND @hyphen<LEN(@token)
                BEGIN
                    SET @lot=LEFT(@token,@hyphen-1);
                    SET @qty=TRY_CONVERT(int,LTRIM(RTRIM(SUBSTRING(@token,@hyphen+1,20))));
                    IF @qty IS NULL OR @qty<=0 THROW 52175,N'LOT payload không đúng định dạng LOT-số lượng.',1;
                END
                ELSE
                BEGIN
                    SET @lot=@token;
                    SET @qty=@qrQty;
                END;
                IF EXISTS(SELECT 1 FROM #LotQty WHERE LOT=@lot)
                    UPDATE #LotQty SET Qty=Qty+@qty WHERE LOT=@lot;
                ELSE INSERT #LotQty(LOT,Qty) VALUES(@lot,@qty);
            END;
            SET @pos=@next+1;
        END;
        IF @tokenCount>1 AND CHARINDEX(N'-',@raw)=0
            THROW 52176,N'QR có nhiều LOT nhưng thiếu số lượng theo từng LOT.',1;
        FETCH NEXT FROM cur INTO @raw,@qrQty;
    END;
    CLOSE cur; DEALLOCATE cur;

    DECLARE @sum bigint;
    SELECT @sum=SUM(CONVERT(bigint,Qty)) FROM #LotQty;
    IF @sum IS NULL OR @sum<>@deliveryQty
        THROW 52177,N'Tổng số lượng LOT đã claim không khớp SOLUONG của dòng giao.',1;

    SELECT @mergedLot=STUFF((
        SELECT N','+LOT+N'-'+CONVERT(nvarchar(20),Qty)
        FROM #LotQty ORDER BY LOT
        FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),1,1,N'');
    IF LEN(@mergedLot)>500
        THROW 52178,N'Chuỗi LOT ghép vượt 500 ký tự (giới hạn cột lịch sử giao hàng); không ghi cắt cụt.',1;

    UPDATE dbo.FVN_DeliveryTmpLine
    SET LOT=@mergedLot,PartNo=COALESCE(PartNo,@partNo),TTPHIEU=N'Đã Thống Kê QR',STATUSDOC=N'OK'
    WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
      AND STT=@STT AND MAHANG=@CustomerPartNo AND SOLUONG=@deliveryQty AND NULLIF(LOT,N'') IS NULL;
    IF @@ROWCOUNT<>1
        THROW 52179,N'Dòng staging thay đổi trong lúc ghép LOT; rollback.',1;
    SELECT @STT AS STT,@CustomerPartNo AS CustomerPartNo,@partNo AS PartNo,@deliveryQty AS Quantity,@mergedLot AS LOT;
END;
GO

/* Recommended single call: TakeLot + LOT consolidation in one caller-owned transaction.
   If exact-sum selection or LOT validation fails, QR claim and staging changes rollback together. */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLotAndMerge',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_TakeLotAndMerge AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_TakeLotAndMerge
    @SiteCode nvarchar(30),
    @DeliveryKind varchar(20),
    @CustomerNo nvarchar(30),
    @CustomerPartNo nvarchar(100),
    @STT int,
    @DeliveryQty int,
    @QrStream varchar(10)='MAIN'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC dbo.usp_FVN_Delivery_TakeLot
            @SiteCode=@SiteCode,@DeliveryKind=@DeliveryKind,@CustomerNo=@CustomerNo,
            @CustomerPartNo=@CustomerPartNo,@STT=@STT,@DeliveryQty=@DeliveryQty,@QrStream=@QrStream;
        EXEC dbo.usp_FVN_Delivery_MergeLot
            @SiteCode=@SiteCode,@DeliveryKind=@DeliveryKind,@CustomerNo=@CustomerNo,
            @CustomerPartNo=@CustomerPartNo,@STT=@STT,@QrStream=@QrStream;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('114',N'Canonical delivery order read, shortage and LOT merge procedures');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114';
GO
