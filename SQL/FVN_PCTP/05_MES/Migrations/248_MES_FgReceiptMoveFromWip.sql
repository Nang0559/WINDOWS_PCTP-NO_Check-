/*
 Migration 248: nhap kho thanh pham = MOVE tu 30-WIP sang slot FG; cong doan cuoi ghi PROD_RECEIPT vao 30-WIP.

 Quy tac (da chot): san xuat xong nhap vao Location MANUFACTURING cua part (IFS default, thuong 30-WIP);
 man hinh "Nhap kho thanh pham" (NHAP_TP) chuyen hang tu WIP sang slot FG (40/50/60/70) bang MOVE,
 nen ton 30-WIP duoc tru that va khop IFS.

 1. MES.usp_FVN_ProductionOperation_Complete: cong doan cuoi cua LOT thanh pham (@NextStepId IS NULL) bat buoc
    @OutputSlotId la slot WIP dang hoat dong va ghi PROD_RECEIPT (ReferenceType OPERATION_WIP_OUTPUT, StockState WIP).
    Neu part co MANUFACTURING default READY (245) thi slot phai la Location do (THROW 53446).
    Part chua co default READY: chap nhan moi slot WIP dang hoat dong (khong chan san xuat khi chua dong bo IFS).
 2. Moi view / trigger / procedure dang doc "nhap kho thanh pham" = PROD_RECEIPT + ReferenceType NHAP_TP duoc ALTER
    de nhan them MOVE + NHAP_TP. Dong cu (PROD_RECEIPT/NHAP_TP truc tiep vao FG) van duoc tinh nen khong sua so cai.
    Phat hien theo sys.sql_modules; module nao khong an toan de tu dong sua thi duoc liet ke de sua tay (khong fail).
 3. MES.vw_FVN_FgReceiptWipDeductionCheck (247): WipCredited chi tinh PROD_RECEIPT OPERATION_WIP_OUTPUT.

 LOT da xong cong doan cuoi TRUOC migration nay khong co ton WIP: NHAP_TP (MOVE) se bao thieu ton WIP.
 Diagnostic cuoi file liet ke cac LOT do de xu ly (dieu chinh ton WIP) truoc khi trien khai ban C#.

 Apply sau 217, 245, 247. Rollback: Rollback/248_ROLLBACK.sql. NOT EXECUTED tren SQL Server trong phien nay.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58020, N'Migration 248 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '217')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '247')
    THROW 58021, N'Cần chạy migration 217, 245 và 247 trước migration 248.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete', N'P') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_PartProductionReceiptDestination', N'V') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotMesLocation', N'U') IS NULL
    THROW 58022, N'Thiếu usp_FVN_ProductionOperation_Complete, vw_FVN_PartProductionReceiptDestination (245) hoặc dbo.FVN_SlotMesLocation.', 1;
GO

/* ===== 1. Cong doan cuoi ghi PROD_RECEIPT vao WIP ===== */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) NOT LIKE N'%G248FinalWip%'
BEGIN
    DECLARE @d nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));

    DECLARE @a1 nvarchar(max) = N'(@NextStepId IS NULL AND @IsFinishedProduct=0))';
    DECLARE @r1 nvarchar(max) = N'(@NextStepId IS NULL /*G248FinalWip*/))';
    IF CHARINDEX(@a1, @d) = 0
        THROW 58023, 'OperationComplete: output-slot condition anchor not found; patch it by hand (see header).', 1;
    SET @d = REPLACE(@d, @a1, @r1);

    DECLARE @a2 nvarchar(max) = N'THROW 53442,''Output Slot is not configured as active WIP.'',1;';
    DECLARE @r2 nvarchar(max) = @a2 + NCHAR(10)
        + N'    IF @NextStepId IS NULL AND EXISTS(SELECT 1 FROM MES.vw_FVN_PartProductionReceiptDestination d0' + NCHAR(10)
        + N'        WHERE d0.SiteCode=@Site AND d0.PartNo=@Part AND d0.ReceiptStatus=''READY'')' + NCHAR(10)
        + N'     AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_PartProductionReceiptDestination d1' + NCHAR(10)
        + N'        JOIN dbo.FVN_SlotMesLocation m1 ON m1.SiteCode=d1.SiteCode AND m1.LocationNo=d1.ReceiptLocationNo' + NCHAR(10)
        + N'         AND m1.SlotId=@OutputSlotId AND m1.IsPrimary=1 AND m1.IsActive=1' + NCHAR(10)
        + N'        WHERE d1.SiteCode=@Site AND d1.PartNo=@Part AND d1.ReceiptStatus=''READY'')' + NCHAR(10)
        + N'     THROW 53446,''Final operation must receive into the part MANUFACTURING default location (IFS).'',1;';
    IF CHARINDEX(@a2, @d) = 0
        THROW 58024, 'OperationComplete: output WIP slot check anchor not found; patch it by hand (see header).', 1;
    SET @d = REPLACE(@d, @a2, @r2);

    DECLARE @c1 int = CHARINDEX(N'CREATE OR ALTER', @d), @c2 int = CHARINDEX(N'CREATE', @d);
    IF @c1 > 0 AND @c1 = @c2 SET @d = STUFF(@d, @c1, 15, N'ALTER');
    ELSE IF @c2 > 0 SET @d = STUFF(@d, @c2, 6, N'ALTER');
    EXEC (@d);
END
GO

/* ===== 2. Module doc "nhap kho thanh pham": PROD_RECEIPT/NHAP_TP -> + MOVE/NHAP_TP ===== */
DECLARE @Manual TABLE (ModuleName nvarchar(300) NOT NULL, Reason nvarchar(200) NOT NULL);
DECLARE @Patched TABLE (ModuleName nvarchar(300) NOT NULL);
DECLARE @name nvarchar(300), @def nvarchar(max), @new nvarchar(max);
DECLARE @pr int, @nt int, @p1 int, @p2 int, @e1 int, @e2 int;
DECLARE @n1 nvarchar(200) = N'MovementType = ''PROD_RECEIPT''';
DECLARE @n2 nvarchar(200) = N'MovementType=''PROD_RECEIPT''';
DECLARE @rep nvarchar(200) = N'MovementType /*G248*/ IN (''PROD_RECEIPT'',''MOVE'')';

DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT QUOTENAME(SCHEMA_NAME(o.schema_id)) + N'.' + QUOTENAME(o.name), m.definition
    FROM sys.sql_modules AS m
    JOIN sys.objects AS o ON o.object_id = m.object_id
    WHERE o.type IN ('V', 'TR', 'P', 'FN', 'IF', 'TF')
      AND m.definition LIKE N'%PROD_RECEIPT%' AND m.definition LIKE N'%NHAP_TP%'
      AND m.definition NOT LIKE N'%G248%'
      AND o.name NOT IN (N'usp_FVN_ProductionOperation_Complete');
OPEN cur;
FETCH NEXT FROM cur INTO @name, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @pr = (LEN(@def + N'x') - 1 - LEN(REPLACE(@def, N'''PROD_RECEIPT''', N'')) ) / LEN(N'''PROD_RECEIPT''');
    SET @nt = (LEN(@def + N'x') - 1 - LEN(REPLACE(@def, N'''NHAP_TP''', N'')) ) / LEN(N'''NHAP_TP''');
    SET @new = REPLACE(REPLACE(@def, @n1, @rep), @n2, @rep);
    SET @e1 = (LEN(@new + N'x') - 1 - LEN(REPLACE(@new, N'/*G248*/', N'')) ) / LEN(N'/*G248*/');

    IF @pr <> @nt OR @e1 <> @pr
        INSERT @Manual VALUES (@name, N'PROD_RECEIPT/NHAP_TP khong di cap 1-1 hoac khac dinh dang: sua tay (them MOVE cho dong NHAP_TP).');
    ELSE
    BEGIN
        DECLARE @k1 int = CHARINDEX(N'CREATE OR ALTER', @new), @k2 int = CHARINDEX(N'CREATE', @new), @k3 int = CHARINDEX(N'ALTER', @new);
        IF @k1 > 0 AND @k1 = @k2 SET @new = STUFF(@new, @k1, 15, N'ALTER');
        ELSE IF @k2 > 0 AND (@k3 = 0 OR @k2 < @k3) SET @new = STUFF(@new, @k2, 6, N'ALTER');
        EXEC (@new);
        INSERT @Patched VALUES (@name);
    END
    FETCH NEXT FROM cur INTO @name, @def;
END
CLOSE cur; DEALLOCATE cur;

SELECT N'PATCHED' AS Result, ModuleName FROM @Patched
UNION ALL
SELECT N'MANUAL: ' + Reason, ModuleName FROM @Manual;
GO

/* ===== 3. 247: WipCredited chi tinh PROD_RECEIPT OPERATION_WIP_OUTPUT ===== */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_FgReceiptWipDeductionCheck')) NOT LIKE N'%G248%'
BEGIN
    DECLARE @v nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_FgReceiptWipDeductionCheck'));
    DECLARE @va nvarchar(max) = N't.MovementType = ''PROD_RECEIPT''';
    IF CHARINDEX(@va, @v) = 0 THROW 58025, 'FgReceiptWipDeductionCheck: PROD_RECEIPT anchor not found.', 1;
    SET @v = REPLACE(@v, @va, N't.MovementType = ''PROD_RECEIPT'' /*G248*/ AND t.ReferenceType = ''OPERATION_WIP_OUTPUT''');
    SET @v = STUFF(@v, CHARINDEX(N'CREATE', @v), 6, N'ALTER');
    EXEC (@v);
END
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '248')
    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('248', N'FG receipt: final operation PROD_RECEIPT into WIP, NHAP_TP = MOVE WIP -> FG');
GO

-- Diagnostic: LOT thanh pham da xong cong doan cuoi nhung chua co ton WIP (hoan tat truoc 248) va con SL chua nhap kho.
SELECT r.SiteCode, r.OrderNo, r.ProductionLotId, r.MaterialLotId, r.ProductPartNo,
       r.ProducedGoodQty, r.ReceivedQty,
       CAST(r.ProducedGoodQty - r.ReceivedQty AS decimal(19, 6)) AS RemainingToReceive,
       ISNULL(w.WipOnHandQty, 0) AS WipOnHandQty
FROM MES.vFVN_ProductionLotFgReconciliation AS r
OUTER APPLY (SELECT SUM(b.OnHandQty) AS WipOnHandQty
             FROM MES.FVN_InventoryBalance AS b
             WHERE b.SiteCode = r.SiteCode AND b.PartNo = r.ProductPartNo
               AND b.MaterialLotId = r.MaterialLotId AND b.StockState = 'WIP') AS w
WHERE r.ProducedGoodQty > r.ReceivedQty AND ISNULL(w.WipOnHandQty, 0) < (r.ProducedGoodQty - r.ReceivedQty)
ORDER BY r.SiteCode, r.ProductPartNo, r.ProductionLotId;
GO
