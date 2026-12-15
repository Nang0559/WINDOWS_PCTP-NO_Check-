/*
 Migration 216: ba guard cho luong San xuat <-> Linh kien <-> Thanh pham (danh gia 2026-12-07).

 1. MES.usp_FVN_ProductionMaterial_Consume (034): them 3 kiem tra TRUOC khi ghi so cai
      61300  Lenh san xuat phai RELEASED/RUNNING (cung quy tac voi usp_FVN_ProductionOperation_Complete).
      61301  PartNo cua LOT linh kien phai bang ComponentPartNo cua dong vat tu lenh (truoc day chi bi bat gian tiep o loi 53454).
      61302  Tong tieu hao (CONSUME) cua dong vat tu + so luong moi khong duoc vuot RequiredQty (dung sai @G216TolPct, mac dinh 0%).
    usp_FVN_ProductionMaterial_ConsumeHandlingUnit (186) goi proc nay nen duoc huong cung guard, khong phai sua.
 2. MES.usp_FVN_ProductionOperation_Complete (034): lenh chi chuyen COMPLETED khi MOI LOT thanh pham (IsFinishedProduct=1)
    cua lenh da hoan thanh cong doan cuoi; CompletedQty = tong FinalGoodQty cac LOT da xong (truoc day: ghi de bang GoodQty cua
    1 LOT va dong lenh ngay khi LOT dau tien xong).
 3. Trigger MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced: tong PROD_RECEIPT/NHAP_TP cua 1 LOT thanh pham khong duoc
    vuot ISNULL(FinalGoodQty,GoodQty) cua ProductionLot (loi 61303). LOT nhap ngoai MES (khong co ProductionLot) khong bi anh huong.

 Va bang OBJECT_DEFINITION (cung kieu 192): chi thay dung 1 dong moi proc, THROW neu khong khop de khong ghi de nham.
 Re-runnable. SQL Server 2016. NOT EXECUTED: viet tu doc code, phai chay thu tren DB co lap (G3/G4) truoc DB57.
 LUU Y van hanh: (a) lenh dang chay co the bi chan neu dinh muc BOM thieu so voi thuc te (phe lieu/giao bu) - dieu chinh @G216TolPct
 hoac RequiredQty; (b) lenh nhieu LOT se khong COMPLETED cho den khi LOT cuoi xong cong doan cuoi; (c) 'PAUSED' khong duoc tieu hao.
 Rollback: Rollback/216_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61304, 'Migration 216 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 61305, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume', N'P') IS NULL THROW 61306, 'Procedure usp_FVN_ProductionMaterial_Consume (034) is missing.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete', N'P') IS NULL THROW 61307, 'Procedure usp_FVN_ProductionOperation_Complete (034) is missing.', 1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL THROW 61308, 'MES.FVN_InventoryTransaction is missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionLot', N'U') IS NULL THROW 61309, 'MES.FVN_ProductionLot is missing.', 1;
GO

/* ===== 1. usp_FVN_ProductionMaterial_Consume ===== */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) NOT LIKE N'%G216TolPct%'
BEGIN
    DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'));
    DECLARE @anchor nvarchar(max) = N'IF @OrderId IS NULL THROW 53451,~Production order material line not found.~,1;';
    DECLARE @repl nvarchar(max) = @anchor + N'
   /* 216 guards */
   DECLARE @G216Status varchar(20),@G216Required decimal(19,6),@G216Consumed decimal(19,6),
           @G216LotPart nvarchar(100),@G216TolPct decimal(9,4)=0;
   SELECT @G216Status=o.Status FROM MES.FVN_ProductionOrder o WHERE o.ProductionOrderId=@OrderId;
   IF @G216Status IS NULL OR @G216Status NOT IN(~RELEASED~,~RUNNING~)
    THROW 61300,~Production order is not executable; component consumption refused.~,1;
   SELECT @G216LotPart=ml.PartNo FROM MES.FVN_MaterialLot ml WHERE ml.MaterialLotId=@MaterialLotId;
   IF @G216LotPart IS NULL OR @G216LotPart<>@ComponentPart
    THROW 61301,~Component LOT part does not match the order material line part.~,1;
   SELECT @G216Required=m.RequiredQty FROM MES.FVN_ProductionOrderMaterial m
    WHERE m.ProductionOrderMaterialId=@ProductionOrderMaterialId;
   SELECT @G216Consumed=ISNULL(SUM(t.Quantity),0)
   FROM MES.FVN_MaterialExecutionEvent e
   JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
   WHERE e.ProductionOrderMaterialId=@ProductionOrderMaterialId AND e.EventType=~CONSUME~;
   IF @G216Consumed+@Quantity>@G216Required*(1+@G216TolPct/100.0)
    THROW 61302,~Consumption exceeds the BOM required quantity of the order material line.~,1;';
    SET @anchor = REPLACE(@anchor, N'~', N'''');
    SET @repl   = REPLACE(@repl,   N'~', N'''');
    IF CHARINDEX(@anchor, @def) = 0
        THROW 61310, 'Consume procedure text did not match the expected anchor; patch it by hand (see header).', 1;
    DECLARE @new nvarchar(max) = REPLACE(@def, @anchor, @repl);
    DECLARE @p int = CHARINDEX(N'CREATE', @new);
    SET @new = STUFF(@new, @p, 6, N'ALTER');
    EXEC (@new);
END
GO

/* ===== 2. usp_FVN_ProductionOperation_Complete ===== */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) NOT LIKE N'%G216AllLotsDone%'
BEGIN
    DECLARE @def2 nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));
    DECLARE @anchor2 nvarchar(max) = N'UPDATE o SET Status=~COMPLETED~,CompletedQty=@GoodQty';
    DECLARE @repl2 nvarchar(max) = N'UPDATE o SET Status=CASE WHEN NOT EXISTS(/*G216AllLotsDone*/
      SELECT 1 FROM MES.FVN_ProductionLot pl2
      WHERE pl2.ProductionOrderId=@OrderId AND pl2.IsFinishedProduct=1
       AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOperationExecution x2
        JOIN MES.FVN_ProductionRoutingStep s2 ON s2.RoutingStepId=x2.RoutingStepId
        WHERE x2.ProductionLotId=pl2.ProductionLotId AND s2.RoutingId=@RoutingId AND s2.IsFinalOutput=1))
     THEN ~COMPLETED~ ELSE o.Status END,
     CompletedQty=ISNULL((SELECT SUM(ISNULL(pl3.FinalGoodQty,0)) FROM MES.FVN_ProductionLot pl3
      WHERE pl3.ProductionOrderId=@OrderId AND pl3.IsFinishedProduct=1
       AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOperationExecution x3
        JOIN MES.FVN_ProductionRoutingStep s3 ON s3.RoutingStepId=x3.RoutingStepId
        WHERE x3.ProductionLotId=pl3.ProductionLotId AND s3.RoutingId=@RoutingId AND s3.IsFinalOutput=1)),0)';
    SET @anchor2 = REPLACE(@anchor2, N'~', N'''');
    SET @repl2   = REPLACE(@repl2,   N'~', N'''');
    IF CHARINDEX(@anchor2, @def2) = 0
        THROW 61311, 'OperationComplete procedure text did not match the expected anchor; patch it by hand (see header).', 1;
    DECLARE @new2 nvarchar(max) = REPLACE(@def2, @anchor2, @repl2);
    DECLARE @p2 int = CHARINDEX(N'CREATE', @new2);
    SET @new2 = STUFF(@new2, @p2, 6, N'ALTER');
    EXEC (@new2);
END
GO

/* ===== 3. Trigger: nhap kho TP khong vuot san luong LOT ===== */
IF OBJECT_ID(N'MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced', N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced;
GO
CREATE TRIGGER MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced
ON MES.FVN_InventoryTransaction
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted WHERE MovementType = 'PROD_RECEIPT' AND ReferenceType = 'NHAP_TP') RETURN;
    IF EXISTS
    (
        SELECT 1
        FROM (SELECT DISTINCT SiteCode, MaterialLotId FROM inserted
              WHERE MovementType = 'PROD_RECEIPT' AND ReferenceType = 'NHAP_TP' AND MaterialLotId IS NOT NULL) i
        JOIN MES.FVN_ProductionLot pl ON pl.MaterialLotId = i.MaterialLotId AND pl.IsFinishedProduct = 1
        CROSS APPLY (SELECT SUM(t.Quantity) AS ReceivedQty
                     FROM MES.FVN_InventoryTransaction t
                     WHERE t.SiteCode = i.SiteCode AND t.MaterialLotId = i.MaterialLotId
                       AND t.MovementType = 'PROD_RECEIPT' AND t.ReferenceType = 'NHAP_TP') r
        WHERE ISNULL(pl.FinalGoodQty, pl.GoodQty) IS NOT NULL
          AND r.ReceivedQty > ISNULL(pl.FinalGoodQty, pl.GoodQty)
    )
        THROW 61303, N'Tong so luong nhap kho thanh pham vuot san luong dat cua LOT san xuat.', 1;
END
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '216')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('216', N'Production consumption guards (status/part/BOM cap), order completion per all LOTs, FG receipt not over produced');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '216';
GO
