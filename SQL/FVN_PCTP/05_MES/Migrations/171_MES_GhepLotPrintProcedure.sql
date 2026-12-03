/*
 Migration 171: khôi phục dbo.Usp_gheplotPrint trong FVN_PCTP (in tem ghép LOT / tách LOT).

 Lỗi hiện trường: "Could not find stored procedure 'Usp_gheplotPrint'" khi bấm In ghép LOT.
 Proc cũ (DB57) phụ thuộc các object Bravo không có trong FVN_PCTP: dbo.B00CtTmp, dbo.usp_sys_DefaultTable,
 dbo.Split và dbo.B20Item. Bản này chạy độc lập: không dùng các object đó.

 Hợp đồng (giữ nguyên để C# SqlRepository.GetGhepLotPrint và report GHEPLOT / GHEPLOT_YMVN không phải đổi):
   EXEC dbo.Usp_gheplotPrint @MACHINE = N'<tên máy>';
   Đọc dbo.TMPLOTGHEP WHERE MachineName = @MACHINE, DISTINCT (LOT, MAHANG). LOT = chuỗi "LOT-SL,LOT-SL,...".
   Trả 1 result set: Model, ShiftCode, Quantity9, DocDate, ItemCode, ItemName, ItemLotCode,
                     EmployeeCode, Group1, DeptName, QRCODE.
 Tên hàng: IFS.FVN_InventoryPart (cột mô tả nếu có), rỗng thì dùng chính mã hàng.
 Model: dbo.FVN_PartOperationalProfile.ModelCode (YMVN: C# ghi đè bằng Gear trước khi in).
 SQL Server 2016 compatible. Rollback: DROP PROCEDURE dbo.Usp_gheplotPrint (bảng TMPLOTGHEP giữ nguyên).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58510,N'Migration 171 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58511,N'Thiếu MES.FVN_SchemaMigration.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='171')
    THROW 58512,N'Migration 171 đã được ghi nhận. Không chạy lại.',1;
GO
/* Bảng staging theo máy (đã có ở DB57); chỉ tạo khi thiếu. */
IF OBJECT_ID(N'dbo.TMPLOTGHEP',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TMPLOTGHEP
    (
        LOT         nvarchar(max) NOT NULL,
        MAHANG      nchar(50)     NOT NULL,
        GIOXUAT     int           NOT NULL,
        Flag        smallint      NOT NULL,
        MachineName nvarchar(50)  NOT NULL CONSTRAINT DF_TMPLOTGHEP_MachineName DEFAULT (N'')
    );
END
ELSE IF COL_LENGTH(N'dbo.TMPLOTGHEP',N'MachineName') IS NULL
    ALTER TABLE dbo.TMPLOTGHEP ADD MachineName nvarchar(50) NOT NULL CONSTRAINT DF_TMPLOTGHEP_MachineName DEFAULT (N'');
GO
IF OBJECT_ID(N'dbo.Usp_gheplotPrint',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.Usp_gheplotPrint AS RETURN 0;');
GO
ALTER PROCEDURE dbo.Usp_gheplotPrint
    @MACHINE NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@MACHINE)),N'') IS NULL
        THROW 58513,N'Usp_gheplotPrint: @MACHINE bắt buộc.',1;

    DECLARE @HasDesc bit = 0, @DescCol sysname = NULL;
    IF OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NOT NULL
    BEGIN
        SELECT TOP (1) @DescCol = c.name
        FROM sys.columns c
        WHERE c.object_id = OBJECT_ID(N'IFS.FVN_InventoryPart')
          AND c.name IN (N'Description',N'PartDescription',N'PartName')
        ORDER BY CASE c.name WHEN N'Description' THEN 0 WHEN N'PartDescription' THEN 1 ELSE 2 END;
        IF @DescCol IS NOT NULL SET @HasDesc = 1;
    END;

    CREATE TABLE #Src (LotChain nvarchar(600) NOT NULL, ItemCode nvarchar(50) NOT NULL);
    INSERT #Src(LotChain, ItemCode)
    SELECT DISTINCT LTRIM(RTRIM(LOT)), LTRIM(RTRIM(MAHANG))
    FROM dbo.TMPLOTGHEP
    WHERE MachineName = @MACHINE AND NULLIF(LTRIM(RTRIM(LOT)),N'') IS NOT NULL;

    /* Tách "LOT-SL,LOT-SL" bằng XML (giữ được thứ tự, không cần dbo.Split). SL = phần sau dấu '-' cuối cùng. */
    CREATE TABLE #Tok (LotChain nvarchar(600) NOT NULL, ItemCode nvarchar(50) NOT NULL, Qty int NOT NULL);
    INSERT #Tok(LotChain, ItemCode, Qty)
    SELECT s.LotChain, s.ItemCode,
           CASE WHEN CHARINDEX(N'-', t.Token) > 0
                     AND ISNUMERIC(RTRIM(SUBSTRING(t.Token, CHARINDEX(N'-', t.Token) + 1, 50))) = 1
                THEN CONVERT(int, RTRIM(SUBSTRING(t.Token, CHARINDEX(N'-', t.Token) + 1, 50)))
                ELSE -1 END
    FROM #Src s
    CROSS APPLY (
        SELECT LTRIM(RTRIM(x.n.value('.','nvarchar(100)'))) AS Token
        FROM (SELECT CAST(N'<r><i>' + REPLACE((SELECT s.LotChain FOR XML PATH('')), N',', N'</i><i>') + N'</i></r>' AS xml) AS d) q
        CROSS APPLY q.d.nodes('/r/i') x(n)
    ) t
    WHERE NULLIF(t.Token,N'') IS NOT NULL;

    IF EXISTS(SELECT 1 FROM #Tok WHERE Qty < 0)
        THROW 58514,N'Usp_gheplotPrint: LOT ghép phải có dạng LOT-SL (SL là số).',1;

    CREATE TABLE #Out
    (
        Model nvarchar(48) NULL, ShiftCode nvarchar(10) NULL, Quantity9 numeric(18,0) NOT NULL,
        DocDate nvarchar(16) NULL, ItemCode nvarchar(50) NOT NULL, ItemName nvarchar(200) NULL,
        ItemLotCode nvarchar(600) NOT NULL, EmployeeCode nvarchar(24) NOT NULL,
        Group1 nvarchar(10) NOT NULL, DeptName nvarchar(50) NOT NULL, QRCODE nvarchar(256) NULL
    );
    INSERT #Out(Quantity9, ItemCode, ItemLotCode, EmployeeCode, Group1, DeptName, DocDate, ShiftCode)
    SELECT SUM(t.Qty), t.ItemCode, t.LotChain, N'', N'', N'',
           /* LOT yyMMdd... → dd/MM/yy như tem cũ */
           RIGHT(LEFT(t.LotChain,6),2) + N'/' + SUBSTRING(t.LotChain,3,2) + N'/' + LEFT(t.LotChain,2),
           SUBSTRING(t.LotChain,12,1)
    FROM #Tok t
    GROUP BY t.LotChain, t.ItemCode;

    UPDATE o SET
        Model = pp.ModelCode,
        QRCODE = LTRIM(RTRIM(o.ItemLotCode)) + N':' + LTRIM(RTRIM(o.ItemCode)) + N':' + o.DocDate + N':' + CONVERT(nvarchar(20), o.Quantity9)
    FROM #Out o
    LEFT JOIN dbo.FVN_PartOperationalProfile pp
           ON pp.PartNo = o.ItemCode AND pp.IsActive = 1;

    IF @HasDesc = 1
    BEGIN
        DECLARE @sql nvarchar(max) = N'
            UPDATE o SET ItemName = LEFT(ip.' + QUOTENAME(@DescCol) + N', 200)
            FROM #Out o
            JOIN IFS.FVN_InventoryPart ip ON ip.PartNo = o.ItemCode;';
        EXEC sys.sp_executesql @sql;
    END;
    UPDATE #Out SET ItemName = ISNULL(NULLIF(LTRIM(RTRIM(ItemName)),N''), ItemCode);

    SELECT Model, ShiftCode, Quantity9, DocDate, ItemCode, ItemName, ItemLotCode, EmployeeCode, Group1, DeptName, QRCODE
    FROM #Out
    ORDER BY ItemLotCode, ItemCode;
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('171',N'Usp_gheplotPrint khong phu thuoc Bravo (in tem ghep LOT)');
GO
