/*
 Migration 289: in tem TÁCH LOT / IN LẠI TEM GỐC của Giao hàng theo chuẩn FVN_PCTP
 (thay dbo.Usp_BarCodeView_ThongKe_Tmp5 + bảng dùng chung dbo.TMPLOTTACH của B7R2_FCC; cùng kiến trúc với migration 171 cho ghép LOT).

 Vì sao cần: migration 239 bắt buộc FIFO khi tự ghép LOT. Khi tem cũ nhất không vừa SL cần lấy, procedure ném 61700 và tem phải được
 TÁCH (form "In Tách Lot") rồi quét lại. Thiếu đường in tách LOT thì 61700 là ngõ cụt.

 Khác bản cũ:
   - Staging theo (SiteCode, MachineName): hai máy in cùng lúc không còn đá dữ liệu của nhau (bản cũ: một bảng dùng chung, C# DELETE cả bảng).
   - Không còn cờ flag / UPDATE flag=0 khi đọc: proc in tem chỉ ĐỌC, in lại bao nhiêu lần cũng cùng kết quả.
   - Không dùng dbo.B20item: mã hàng do form truyền (lấy từ chính QR tem gốc), tên hàng từ IFS.FVN_InventoryPart, Model từ dbo.FVN_PartOperationalProfile.
   - Kiểm tra nhóm: mỗi tem gốc (SourceLotNo + PartNo) phải chia ĐÚNG bằng SL tem gốc (tách 2/3 phần hoặc in lại nguyên tem).
   - Nhật ký dbo.FVN_DeliveryTachLotLog: ai tách / in lại tem nào (bản cũ không lưu gì).
 Dataset in tem có đúng 11 cột của report GHEPLOT / GHEPLOT_YMVN (như usp_FVN_Report_MergeLotLabel, migration 171):
   Model, ShiftCode, Quantity9, DocDate, ItemCode, ItemName, ItemLotCode, EmployeeCode, Group1, DeptName, QRCODE
 LOT in = LOT gốc + 4 chữ số SL đệm 0 (hậu tố phải khớp SL, 1..9999) - đúng quy ước của tem tách cũ; QR = LOT:ITEM:DD/MM/YY:SL.
 Ca = ký tự thứ 12 của LOT (như migration 171). Gear của khách YMVN do ứng dụng điền vào cột Model từ dbo.FVN_Gear (giống FormGhepLotThuCong).
 THROW 61900-61915. SQL Server 2016 compatible (tạo proc rỗng rồi ALTER; không dùng STRING_AGG). Chưa chạy trên SQL Server.
 Rollback: Rollback/289_ROLLBACK.sql. Apply after 288.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61900, N'Migration 289 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 61901, N'Thiếu MES.FVN_SchemaMigration.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '288') THROW 61902, N'Phải chạy migration 288 trước migration 289.', 1;
IF OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL THROW 61903, N'Thiếu dbo.FVN_PCTPSite.', 1;
GO

/* ---------- 1. Staging theo Site + máy ---------- */
IF OBJECT_ID(N'dbo.FVN_DeliveryTachLotPrintTmp', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryTachLotPrintTmp
    (
        TachLotPrintId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryTachLotPrintTmp PRIMARY KEY,
        SiteCode      nvarchar(30)  NOT NULL,
        MachineName   nvarchar(50)  NOT NULL,
        Stt           int           NOT NULL,
        PartNo        nvarchar(100) NOT NULL,
        LotFull       nvarchar(50)  NOT NULL,   -- LOT gốc + 4 số SL đệm 0
        Qty           int           NOT NULL,
        SourceLotNo   nvarchar(50)  NOT NULL,   -- LOT gốc (không hậu tố) của tem được tách / in lại
        SourceQty     int           NOT NULL,   -- SL của tem gốc
        CreatedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_DeliveryTachLotPrintTmp_Created DEFAULT (SYSUTCDATETIME()),
        CreatedBy     nvarchar(100) NULL,
        CONSTRAINT FK_FVN_DeliveryTachLotPrintTmp_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT UQ_FVN_DeliveryTachLotPrintTmp UNIQUE (SiteCode, MachineName, Stt),
        CONSTRAINT CK_FVN_DeliveryTachLotPrintTmp_Qty CHECK (Qty BETWEEN 1 AND 9999 AND SourceQty BETWEEN 1 AND 9999)
    );
END;
GO

/* ---------- 2. Nhật ký (append-only) ---------- */
IF OBJECT_ID(N'dbo.FVN_DeliveryTachLotLog', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryTachLotLog
    (
        TachLotLogId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryTachLotLog PRIMARY KEY,
        SiteCode     nvarchar(30)  NOT NULL,
        MachineName  nvarchar(50)  NOT NULL,
        PartNo       nvarchar(100) NOT NULL,
        SourceLotNo  nvarchar(50)  NOT NULL,
        SourceQty    int           NOT NULL,
        LotFull      nvarchar(50)  NOT NULL,
        Qty          int           NOT NULL,
        PartCount    int           NOT NULL,   -- 1 = in lại tem gốc; 2..n = số tem con của lần tách
        StagedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_DeliveryTachLotLog_At DEFAULT (SYSUTCDATETIME()),
        StagedBy     nvarchar(100) NULL,
        CONSTRAINT FK_FVN_DeliveryTachLotLog_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
    CREATE INDEX IX_FVN_DeliveryTachLotLog_Lot ON dbo.FVN_DeliveryTachLotLog (SiteCode, PartNo, SourceLotNo, StagedAtUtc DESC);
END;
GO

IF TYPE_ID(N'dbo.FVN_TachLotPrintLineType') IS NULL
    CREATE TYPE dbo.FVN_TachLotPrintLineType AS TABLE
    (
        Stt         int           NOT NULL,
        PartNo      nvarchar(100) NOT NULL,
        LotFull     nvarchar(50)  NOT NULL,
        Qty         int           NOT NULL,
        SourceLotNo nvarchar(50)  NOT NULL,
        SourceQty   int           NOT NULL
    );
GO

/* ---------- 3. Stage: kiểm tra toàn bộ rồi thay dòng của (Site, Máy) trong một transaction ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_StageTachLotPrint', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_StageTachLotPrint AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_StageTachLotPrint
    @SiteCode    nvarchar(30),
    @MachineName nvarchar(50),
    @Lines       dbo.FVN_TachLotPrintLineType READONLY,
    @Actor       nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    SET @MachineName = LTRIM(RTRIM(@MachineName));
    IF NULLIF(@SiteCode, N'') IS NULL THROW 61904, N'SiteCode bắt buộc.', 1;
    IF NULLIF(@MachineName, N'') IS NULL THROW 61905, N'MachineName bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode) THROW 61906, N'SiteCode không tồn tại.', 1;
    IF NOT EXISTS (SELECT 1 FROM @Lines) THROW 61907, N'Không có dòng tem để in.', 1;

    IF EXISTS (SELECT 1 FROM @Lines
               WHERE NULLIF(LTRIM(RTRIM(PartNo)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(LotFull)), N'') IS NULL
                  OR NULLIF(LTRIM(RTRIM(SourceLotNo)), N'') IS NULL)
        THROW 61908, N'Dòng tem thiếu PartNo, LOT hoặc LOT gốc.', 1;
    IF EXISTS (SELECT 1 FROM @Lines GROUP BY Stt HAVING COUNT(*) > 1) THROW 61909, N'STT dòng tem bị trùng.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE Qty < 1 OR Qty > 9999 OR SourceQty < 1 OR SourceQty > 9999)
        THROW 61910, N'Số lượng tem phải từ 1 đến 9999 (LOT in có đúng 4 chữ số SL).', 1;
    IF EXISTS (SELECT 1 FROM @Lines
               WHERE RIGHT(LTRIM(RTRIM(LotFull)), 4) <> RIGHT(N'0000' + CONVERT(nvarchar(20), Qty), 4))
        THROW 61911, N'Hậu tố 4 số của LOT in phải khớp số lượng tem.', 1;
    IF EXISTS (SELECT 1 FROM @Lines
               WHERE LTRIM(RTRIM(LotFull)) <> LTRIM(RTRIM(SourceLotNo)) + RIGHT(N'0000' + CONVERT(nvarchar(20), Qty), 4))
        THROW 61912, N'LOT in phải bằng LOT gốc cộng 4 số SL của tem.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE LEFT(LTRIM(RTRIM(LotFull)), 6) LIKE N'%[^0-9]%' OR LEN(LTRIM(RTRIM(LotFull))) < 11)
        THROW 61913, N'LOT không hợp lệ: phải bắt đầu bằng ngày sản xuất yyMMdd (6 chữ số).', 1;
    IF EXISTS (SELECT 1
               FROM (SELECT LTRIM(RTRIM(PartNo)) AS PartNo, LTRIM(RTRIM(SourceLotNo)) AS SourceLotNo,
                            SUM(Qty) AS SumQty, MIN(SourceQty) AS SrcQty, MAX(SourceQty) AS SrcQtyMax
                     FROM @Lines GROUP BY LTRIM(RTRIM(PartNo)), LTRIM(RTRIM(SourceLotNo))) g
               WHERE g.SumQty <> g.SrcQty OR g.SrcQty <> g.SrcQtyMax)
        THROW 61914, N'Tổng SL các tem con phải bằng đúng SL tem gốc.', 1;

    BEGIN TRANSACTION;
        DELETE dbo.FVN_DeliveryTachLotPrintTmp WHERE SiteCode = @SiteCode AND MachineName = @MachineName;
        INSERT dbo.FVN_DeliveryTachLotPrintTmp (SiteCode, MachineName, Stt, PartNo, LotFull, Qty, SourceLotNo, SourceQty, CreatedBy)
        SELECT @SiteCode, @MachineName, Stt, LTRIM(RTRIM(PartNo)), LTRIM(RTRIM(LotFull)), Qty,
               LTRIM(RTRIM(SourceLotNo)), SourceQty, @Actor
        FROM @Lines;

        INSERT dbo.FVN_DeliveryTachLotLog (SiteCode, MachineName, PartNo, SourceLotNo, SourceQty, LotFull, Qty, PartCount, StagedBy)
        SELECT @SiteCode, @MachineName, LTRIM(RTRIM(l.PartNo)), LTRIM(RTRIM(l.SourceLotNo)), l.SourceQty, LTRIM(RTRIM(l.LotFull)), l.Qty,
               COUNT(*) OVER (PARTITION BY LTRIM(RTRIM(l.PartNo)), LTRIM(RTRIM(l.SourceLotNo))), @Actor
        FROM @Lines l;
    COMMIT TRANSACTION;

    SELECT COUNT(*) AS StagedCount FROM dbo.FVN_DeliveryTachLotPrintTmp WHERE SiteCode = @SiteCode AND MachineName = @MachineName;
END;
GO

/* ---------- 4. Dataset in tem (chỉ đọc) ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_Report_SplitLotLabel', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Report_SplitLotLabel AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Report_SplitLotLabel
    @SiteCode    nvarchar(30),
    @MachineName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    SET @MachineName = LTRIM(RTRIM(@MachineName));
    IF NULLIF(@SiteCode, N'') IS NULL THROW 61904, N'SiteCode bắt buộc.', 1;
    IF NULLIF(@MachineName, N'') IS NULL THROW 61905, N'MachineName bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_DeliveryTachLotPrintTmp WHERE SiteCode = @SiteCode AND MachineName = @MachineName)
        THROW 61915, N'Chưa có dòng tem tách LOT nào cho máy này (chạy usp_FVN_Delivery_StageTachLotPrint trước).', 1;

    CREATE TABLE #Out
    (
        Stt int NOT NULL,
        Model nvarchar(48) NULL, ShiftCode nvarchar(10) NULL, Quantity9 numeric(18,0) NOT NULL,
        DocDate nvarchar(16) NULL, ItemCode nvarchar(100) NOT NULL, ItemName nvarchar(200) NULL,
        ItemLotCode nvarchar(600) NOT NULL, EmployeeCode nvarchar(24) NOT NULL,
        Group1 nvarchar(10) NOT NULL, DeptName nvarchar(50) NOT NULL, QRCODE nvarchar(256) NULL
    );
    INSERT #Out (Stt, Quantity9, ItemCode, ItemLotCode, EmployeeCode, Group1, DeptName, DocDate, ShiftCode)
    SELECT t.Stt, t.Qty, t.PartNo, t.LotFull, N'', N'', N'',
           RIGHT(LEFT(t.LotFull, 6), 2) + N'/' + SUBSTRING(t.LotFull, 3, 2) + N'/' + LEFT(t.LotFull, 2),   -- yyMMdd → dd/MM/yy như tem cũ
           SUBSTRING(t.LotFull, 12, 1)
    FROM dbo.FVN_DeliveryTachLotPrintTmp t
    WHERE t.SiteCode = @SiteCode AND t.MachineName = @MachineName;

    UPDATE o SET Model = pp.ModelCode,
                 QRCODE = LTRIM(RTRIM(o.ItemLotCode)) + N':' + LTRIM(RTRIM(o.ItemCode)) + N':' + o.DocDate + N':' + CONVERT(nvarchar(20), o.Quantity9)
    FROM #Out o
    LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode = @SiteCode AND pp.PartNo = o.ItemCode AND pp.IsActive = 1;

    DECLARE @DescCol sysname = NULL;
    IF OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NOT NULL
        SELECT TOP (1) @DescCol = c.name FROM sys.columns c
        WHERE c.object_id = OBJECT_ID(N'IFS.FVN_InventoryPart') AND c.name IN (N'Description', N'PartDescription', N'PartName')
        ORDER BY CASE c.name WHEN N'Description' THEN 0 WHEN N'PartDescription' THEN 1 ELSE 2 END;
    IF @DescCol IS NOT NULL
    BEGIN
        DECLARE @sql nvarchar(max) = N'UPDATE o SET ItemName = LEFT(ip.' + QUOTENAME(@DescCol) + N', 200)
            FROM #Out o JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = o.ItemCode;';
        EXEC sys.sp_executesql @sql, N'@SiteCode nvarchar(30)', @SiteCode = @SiteCode;
    END;
    UPDATE #Out SET ItemName = ISNULL(NULLIF(LTRIM(RTRIM(ItemName)), N''), ItemCode);

    SELECT Model, ShiftCode, Quantity9, DocDate, ItemCode, ItemName, ItemLotCode, EmployeeCode, Group1, DeptName, QRCODE
    FROM #Out ORDER BY Stt;
END;
GO

INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
VALUES ('289', N'Delivery split-lot label print: FVN_DeliveryTachLotPrintTmp + Stage/Report procedures + log (replaces Usp_BarCodeView_ThongKe_Tmp5)');
GO
