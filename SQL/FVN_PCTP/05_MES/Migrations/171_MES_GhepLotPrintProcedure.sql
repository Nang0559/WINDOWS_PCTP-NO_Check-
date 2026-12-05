/*
 Migration 171: in tem ghép LOT / tách LOT theo chuẩn FVN_PCTP (thay Usp_gheplotPrint + TMPLOTGHEP của DB57).

 Lỗi hiện trường: "Could not find stored procedure 'Usp_gheplotPrint'". Proc cũ phụ thuộc object Bravo
 (dbo.B00CtTmp, dbo.usp_sys_DefaultTable, dbo.Split, dbo.B20Item) không có trong FVN_PCTP, nên không dựng lại nguyên bản.

 Object mới (tất cả tiền tố FVN, theo Site, theo máy in):
   dbo.FVN_DeliveryGhepLotPrintTmp        bảng staging (SiteCode + MachineName), thay dbo.TMPLOTGHEP
   dbo.FVN_GhepLotPrintLineType           table type truyền các dòng LOT ghép đã chọn
   dbo.usp_FVN_Delivery_StageGhepLotPrint thay toàn bộ dòng của (Site, Máy) trong một transaction
   dbo.usp_FVN_Report_MergeLotLabel       dataset in tem, cùng cột với report GHEPLOT / GHEPLOT_YMVN:
                                          Model, ShiftCode, Quantity9, DocDate, ItemCode, ItemName, ItemLotCode,
                                          EmployeeCode, Group1, DeptName, QRCODE
 Tên hàng: IFS.FVN_InventoryPart (cột mô tả nếu có, rỗng thì lấy mã hàng); Model: dbo.FVN_PartOperationalProfile.ModelCode.

 SQL Server 2016 RTM (13.0.1742), compatibility level 130: không dùng CREATE OR ALTER, STRING_AGG, STRING_SPLIT;
 dùng "tạo stub nếu thiếu + ALTER", XML để tách token, TRY_CONVERT, THROW (đều có từ 2012/2016 RTM).
 Rollback: DROP PROCEDURE dbo.usp_FVN_Report_MergeLotLabel, dbo.usp_FVN_Delivery_StageGhepLotPrint;
           DROP TYPE dbo.FVN_GhepLotPrintLineType; DROP TABLE dbo.FVN_DeliveryGhepLotPrintTmp (chỉ là dữ liệu tạm).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58510,N'Migration 171 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58511,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='170')
    THROW 58515,N'Phải chạy migration 170 trước migration 171.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='171')
    THROW 58512,N'Migration 171 đã được ghi nhận. Không chạy lại.',1;
IF OBJECT_ID(N'dbo.FVN_PCTPSite',N'U') IS NULL
    THROW 58516,N'Thiếu dbo.FVN_PCTPSite.',1;
GO
IF OBJECT_ID(N'dbo.FVN_DeliveryGhepLotPrintTmp',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryGhepLotPrintTmp
    (
        GhepLotPrintId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryGhepLotPrintTmp PRIMARY KEY,
        SiteCode      nvarchar(30)  NOT NULL,
        MachineName   nvarchar(50)  NOT NULL,
        PartNo        nvarchar(100) NOT NULL,            -- factory part (mã trên STOCKTP)
        LotChain      nvarchar(600) NOT NULL,            -- "LOT-SL,LOT-SL,..."
        CreatedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_DeliveryGhepLotPrintTmp_Created DEFAULT (SYSUTCDATETIME()),
        CreatedBy     nvarchar(100) NULL,
        CONSTRAINT FK_FVN_DeliveryGhepLotPrintTmp_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT UQ_FVN_DeliveryGhepLotPrintTmp UNIQUE (SiteCode, MachineName, PartNo, LotChain)
    );
END;
GO
IF TYPE_ID(N'dbo.FVN_GhepLotPrintLineType') IS NULL
    CREATE TYPE dbo.FVN_GhepLotPrintLineType AS TABLE
    (
        PartNo   nvarchar(100) NOT NULL,
        LotChain nvarchar(600) NOT NULL
    );
GO
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_StageGhepLotPrint',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_StageGhepLotPrint AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_StageGhepLotPrint
    @SiteCode    nvarchar(30),
    @MachineName nvarchar(50),
    @Lines       dbo.FVN_GhepLotPrintLineType READONLY,
    @Actor       nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    SET @MachineName = LTRIM(RTRIM(@MachineName));
    IF NULLIF(@SiteCode,N'') IS NULL THROW 58520,N'SiteCode bắt buộc.',1;
    IF NULLIF(@MachineName,N'') IS NULL THROW 58521,N'MachineName bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode) THROW 58522,N'SiteCode không tồn tại.',1;
    IF EXISTS(SELECT 1 FROM @Lines WHERE NULLIF(LTRIM(RTRIM(PartNo)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(LotChain)),N'') IS NULL)
        THROW 58523,N'Dòng ghép LOT thiếu PartNo hoặc LotChain.',1;

    BEGIN TRAN;
        DELETE dbo.FVN_DeliveryGhepLotPrintTmp WHERE SiteCode=@SiteCode AND MachineName=@MachineName;
        INSERT dbo.FVN_DeliveryGhepLotPrintTmp(SiteCode,MachineName,PartNo,LotChain,CreatedBy)
        SELECT DISTINCT @SiteCode,@MachineName,LTRIM(RTRIM(PartNo)),LTRIM(RTRIM(LotChain)),@Actor FROM @Lines;
    COMMIT;
    SELECT COUNT(*) AS StagedCount FROM dbo.FVN_DeliveryGhepLotPrintTmp WHERE SiteCode=@SiteCode AND MachineName=@MachineName;
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_Report_MergeLotLabel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Report_MergeLotLabel AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Report_MergeLotLabel
    @SiteCode    nvarchar(30),
    @MachineName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    SET @MachineName = LTRIM(RTRIM(@MachineName));
    IF NULLIF(@SiteCode,N'') IS NULL THROW 58530,N'SiteCode bắt buộc.',1;
    IF NULLIF(@MachineName,N'') IS NULL THROW 58531,N'MachineName bắt buộc.',1;

    /* Tách "LOT-SL,LOT-SL" bằng XML; SL = phần sau dấu '-' cuối cùng của token. */
    CREATE TABLE #Tok (PartNo nvarchar(100) NOT NULL, LotChain nvarchar(600) NOT NULL, Token nvarchar(100) NOT NULL, Qty int NULL);
    INSERT #Tok(PartNo,LotChain,Token)
    SELECT s.PartNo, s.LotChain, LTRIM(RTRIM(x.n.value('.','nvarchar(100)')))
    FROM dbo.FVN_DeliveryGhepLotPrintTmp s
    CROSS APPLY (SELECT CAST(N'<r><i>' + REPLACE((SELECT s.LotChain FOR XML PATH('')), N',', N'</i><i>') + N'</i></r>' AS xml) AS d) q
    CROSS APPLY q.d.nodes('/r/i') x(n)
    WHERE s.SiteCode=@SiteCode AND s.MachineName=@MachineName;

    DELETE #Tok WHERE Token=N'';
    UPDATE #Tok SET Qty = TRY_CONVERT(int, LTRIM(RTRIM(RIGHT(Token, CHARINDEX(N'-', REVERSE(Token)) - 1))))
    WHERE CHARINDEX(N'-', Token) > 0 AND CHARINDEX(N'-', REVERSE(Token)) > 1;
    IF EXISTS(SELECT 1 FROM #Tok WHERE Qty IS NULL OR Qty<=0)
        THROW 58532,N'LOT ghép phải có dạng LOT-SL với SL là số nguyên dương.',1;

    CREATE TABLE #Out
    (
        Model nvarchar(48) NULL, ShiftCode nvarchar(10) NULL, Quantity9 numeric(18,0) NOT NULL,
        DocDate nvarchar(16) NULL, ItemCode nvarchar(100) NOT NULL, ItemName nvarchar(200) NULL,
        ItemLotCode nvarchar(600) NOT NULL, EmployeeCode nvarchar(24) NOT NULL,
        Group1 nvarchar(10) NOT NULL, DeptName nvarchar(50) NOT NULL, QRCODE nvarchar(256) NULL
    );
    INSERT #Out(Quantity9,ItemCode,ItemLotCode,EmployeeCode,Group1,DeptName,DocDate,ShiftCode)
    SELECT SUM(t.Qty), t.PartNo, t.LotChain, N'', N'', N'',
           RIGHT(LEFT(t.LotChain,6),2) + N'/' + SUBSTRING(t.LotChain,3,2) + N'/' + LEFT(t.LotChain,2),   -- yyMMdd.. → dd/MM/yy như tem cũ
           SUBSTRING(t.LotChain,12,1)
    FROM #Tok t GROUP BY t.PartNo, t.LotChain;

    UPDATE o SET Model = pp.ModelCode,
                 QRCODE = LTRIM(RTRIM(o.ItemLotCode)) + N':' + LTRIM(RTRIM(o.ItemCode)) + N':' + o.DocDate + N':' + CONVERT(nvarchar(20),o.Quantity9)
    FROM #Out o
    LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode=@SiteCode AND pp.PartNo=o.ItemCode AND pp.IsActive=1;

    DECLARE @DescCol sysname = NULL;
    IF OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NOT NULL
        SELECT TOP (1) @DescCol = c.name FROM sys.columns c
        WHERE c.object_id=OBJECT_ID(N'IFS.FVN_InventoryPart') AND c.name IN (N'Description',N'PartDescription',N'PartName')
        ORDER BY CASE c.name WHEN N'Description' THEN 0 WHEN N'PartDescription' THEN 1 ELSE 2 END;
    IF @DescCol IS NOT NULL
    BEGIN
        DECLARE @sql nvarchar(max) = N'UPDATE o SET ItemName = LEFT(ip.' + QUOTENAME(@DescCol) + N',200)
            FROM #Out o JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=@SiteCode AND ip.PartNo=o.ItemCode;';
        EXEC sys.sp_executesql @sql, N'@SiteCode nvarchar(30)', @SiteCode=@SiteCode;
    END;
    UPDATE #Out SET ItemName = ISNULL(NULLIF(LTRIM(RTRIM(ItemName)),N''), ItemCode);

    SELECT Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemName,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE
    FROM #Out ORDER BY ItemLotCode, ItemCode;
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('171',N'In tem ghep LOT: FVN_DeliveryGhepLotPrintTmp + usp_FVN_Delivery_StageGhepLotPrint + usp_FVN_Report_MergeLotLabel');
GO
