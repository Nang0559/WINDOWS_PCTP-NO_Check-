/*
 Migration 217: hoan thien luong San xuat <-> Linh kien <-> Thanh pham sau 216 (danh gia 2026-12-07, commit b2e854b3).
 Yeu cau: da ap dung 216.

 1. MES.FVN_ProductionGuardPolicy (moi): bang cau hinh guard. Khoa CONSUME_TOLERANCE_PCT (mac dinh 0) thay cho @G216TolPct hard-code
    trong usp_FVN_ProductionMaterial_Consume. Doi dung sai bang UPDATE bang nay, khong can sua procedure.
 2. usp_FVN_ProductionOperation_Complete:
    a) FVN_ProductionLot.FinalGoodQty chi duoc ghi o cong doan cuoi (@NextStepId IS NULL). Truoc day bi ghi de o MOI cong doan,
       nen 216 (CompletedQty, tran nhap kho) dua tren so lieu cong doan trung gian. FinalNgQty van cong don nhu cu.
    b) CompletedQty cua lenh bi chan tren PlannedQty. LOI cua 216: CK_MES_Order_Qty yeu cau CompletedQty<=PlannedQty,
       lenh san xuat vuot ke hoach se lam OperationComplete cong doan cuoi that bai.
 3. Trigger tr_FVN_InventoryTransaction_FgReceiptNotOverProduced: khoa UPDLOCK,HOLDLOCK dong ProductionLot de hai phien nhap
    cung 1 LOT khong cung vuot tran (phien thua cho phien truoc commit roi moi tinh tong). Co the sinh deadlock -> mot phien bi
    rollback an toan, khong nhap vuot.
 4. View doi soat (chi doc, khong chan nghiep vu):
    MES.vFVN_ProductionLotComponentReconciliation  - tieu hao thuc te so voi dinh muc theo tung LOT thanh pham x dong vat tu.
    MES.vFVN_ProductionLotFgReconciliation         - san luong LOT so voi so da nhap kho thanh pham (NHAP_TP).

 Khong lam: khong chan OperationComplete khi tieu hao thieu (chua co bang chung chay thuc te; dung view de phat hien truoc).
 Dinh muc moi LOT = RequiredQty / PlannedQty cua lenh x (FinalGoodQty hoac GoodQty + FinalNgQty) - xap xi, chua tach theo cong doan.
 Re-runnable. SQL Server 2016. NOT EXECUTED: viet tu doc code, phai chay thu tren DB co lap truoc DB57.
 Rollback: Rollback/217_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61330, 'Migration 217 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '216') THROW 61331, 'Migration 216 must be applied first.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) NOT LIKE N'%G216TolPct%' THROW 61332, 'Consume procedure does not contain the 216 guards.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) NOT LIKE N'%G216AllLotsDone%' THROW 61333, 'OperationComplete procedure does not contain the 216 change.', 1;
GO

/* ===== 1. Bang chinh sach guard + patch Consume doc dung sai ===== */
IF OBJECT_ID(N'MES.FVN_ProductionGuardPolicy', N'U') IS NULL
CREATE TABLE MES.FVN_ProductionGuardPolicy
(
    PolicyKey     varchar(60)   NOT NULL CONSTRAINT PK_FVN_ProductionGuardPolicy PRIMARY KEY,
    NumericValue  decimal(19,6) NOT NULL,
    Description   nvarchar(300) NULL,
    UpdatedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ProductionGuardPolicy_At DEFAULT (SYSUTCDATETIME()),
    UpdatedBy     nvarchar(100) NULL,
    CONSTRAINT CK_FVN_ProductionGuardPolicy_Tol CHECK (PolicyKey <> 'CONSUME_TOLERANCE_PCT' OR NumericValue BETWEEN 0 AND 100)
);
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionGuardPolicy WHERE PolicyKey = 'CONSUME_TOLERANCE_PCT')
    INSERT MES.FVN_ProductionGuardPolicy (PolicyKey, NumericValue, Description, UpdatedBy)
    VALUES ('CONSUME_TOLERANCE_PCT', 0, N'Dung sai % tren RequiredQty cua dong vat tu lenh khi tieu hao (guard 61302). 0 = khong cho vuot.', N'migration 217');
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) NOT LIKE N'%G217Policy%'
BEGIN
    DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'));
    DECLARE @anchor nvarchar(max) = N'IF @G216Consumed+@Quantity>@G216Required*(1+@G216TolPct/100.0)';
    DECLARE @repl nvarchar(max) = N'SELECT @G216TolPct=ISNULL((SELECT p.NumericValue FROM MES.FVN_ProductionGuardPolicy p WHERE p.PolicyKey=~CONSUME_TOLERANCE_PCT~),0); /*G217Policy*/
   ' + @anchor;
    SET @repl = REPLACE(@repl, N'~', N'''');
    IF CHARINDEX(@anchor, @def) = 0
        THROW 61334, 'Consume procedure text did not match the expected 216 anchor; patch it by hand (see header).', 1;
    DECLARE @new nvarchar(max) = REPLACE(@def, @anchor, @repl);
    SET @new = STUFF(@new, CHARINDEX(N'CREATE', @new), 6, N'ALTER');
    EXEC (@new);
END
GO

/* ===== 2. usp_FVN_ProductionOperation_Complete: FinalGoodQty chi o cong doan cuoi + chan CompletedQty <= PlannedQty ===== */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) NOT LIKE N'%G217FinalQty%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) NOT LIKE N'%G217CapPlanned%'
BEGIN
    DECLARE @d nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));

    IF @d NOT LIKE N'%G217FinalQty%'
    BEGIN
        DECLARE @a1 nvarchar(max) = N'SET FinalGoodQty=@GoodQty,FinalNgQty=ISNULL(FinalNgQty,0)+@NgQty';
        DECLARE @r1 nvarchar(max) = N'SET /*G217FinalQty*/ FinalGoodQty=CASE WHEN @NextStepId IS NULL THEN @GoodQty ELSE FinalGoodQty END,FinalNgQty=ISNULL(FinalNgQty,0)+@NgQty';
        IF CHARINDEX(@a1, @d) = 0 THROW 61335, 'OperationComplete: FinalGoodQty anchor not found; patch it by hand (see header).', 1;
        SET @d = REPLACE(@d, @a1, @r1);
    END

    IF @d NOT LIKE N'%G217CapPlanned%'
    BEGIN
        DECLARE @a2s nvarchar(max) = N'CompletedQty=ISNULL((SELECT SUM(ISNULL(pl3.FinalGoodQty,0))';
        DECLARE @r2s nvarchar(max) = N'CompletedQty=(SELECT /*G217CapPlanned*/ CASE WHEN q.v>o.PlannedQty THEN o.PlannedQty ELSE q.v END FROM (SELECT ISNULL((SELECT SUM(ISNULL(pl3.FinalGoodQty,0))';
        DECLARE @a2e nvarchar(max) = N's3.IsFinalOutput=1)),0)';
        DECLARE @r2e nvarchar(max) = N's3.IsFinalOutput=1)),0) AS v) q)';
        IF CHARINDEX(@a2s, @d) = 0 OR CHARINDEX(@a2e, @d) = 0 THROW 61336, 'OperationComplete: CompletedQty anchor not found; patch it by hand (see header).', 1;
        SET @d = REPLACE(REPLACE(@d, @a2s, @r2s), @a2e, @r2e);
    END

    SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'ALTER');
    EXEC (@d);
END
GO

/* ===== 3. Trigger nhap kho TP: khoa dong ProductionLot de tuan tu hoa nhap dong thoi ===== */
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
        JOIN MES.FVN_ProductionLot pl WITH (UPDLOCK, HOLDLOCK) /*G217Lock*/
          ON pl.MaterialLotId = i.MaterialLotId AND pl.IsFinishedProduct = 1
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

/* ===== 4. View doi soat ===== */
CREATE OR ALTER VIEW MES.vFVN_ProductionLotComponentReconciliation
AS
WITH Lot AS
(
    SELECT pl.ProductionLotId, pl.ProductionOrderId, pl.MaterialLotId AS FinishedMaterialLotId, o.SiteCode, o.OrderNo,
           o.ProductPartNo, o.PlannedQty,
           ISNULL(pl.FinalGoodQty, pl.GoodQty) AS GoodQty,
           ISNULL(pl.FinalNgQty, pl.NgQty)     AS NgQty,
           CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ProductionOperationExecution x
                             JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId = x.RoutingStepId
                             WHERE x.ProductionLotId = pl.ProductionLotId AND s.IsFinalOutput = 1)
                THEN 1 ELSE 0 END AS FinalDone
    FROM MES.FVN_ProductionLot pl
    JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = pl.ProductionOrderId
    WHERE pl.IsFinishedProduct = 1
),
Used AS
(
    SELECT g.ProductionOrderId, g.FinishedLotId, e.ProductionOrderMaterialId, SUM(g.ConsumedQty) AS ConsumedQty
    FROM MES.FVN_FinishedLotGenealogy g
    JOIN MES.FVN_MaterialExecutionEvent e ON e.MaterialExecutionEventId = g.MaterialExecutionEventId
    GROUP BY g.ProductionOrderId, g.FinishedLotId, e.ProductionOrderMaterialId
),
Tol AS
(
    SELECT ISNULL((SELECT NumericValue FROM MES.FVN_ProductionGuardPolicy WHERE PolicyKey = 'CONSUME_TOLERANCE_PCT'), 0) AS Pct
)
SELECT l.SiteCode, l.OrderNo, l.ProductionOrderId, l.ProductionLotId, l.FinishedMaterialLotId, l.ProductPartNo,
       m.ProductionOrderMaterialId, m.ComponentPartNo, m.OperationNo, m.IsBackflush, m.UomCode,
       l.GoodQty, l.NgQty, l.FinalDone,
       CONVERT(decimal(19,6), m.RequiredQty / NULLIF(l.PlannedQty, 0))                          AS QtyPerUnit,
       CONVERT(decimal(19,6), m.RequiredQty / NULLIF(l.PlannedQty, 0) * (l.GoodQty + l.NgQty)) AS ExpectedQty,
       ISNULL(u.ConsumedQty, 0)                                                                 AS ConsumedQty,
       CONVERT(decimal(19,6), ISNULL(u.ConsumedQty, 0) - m.RequiredQty / NULLIF(l.PlannedQty, 0) * (l.GoodQty + l.NgQty)) AS VarianceQty,
       CASE
           WHEN l.FinalDone = 0 THEN 'IN_PROGRESS'
           WHEN m.IsBackflush = 1 THEN 'BACKFLUSH'
           WHEN ISNULL(u.ConsumedQty, 0) = 0 THEN 'NO_CONSUMPTION'
           WHEN ISNULL(u.ConsumedQty, 0) > m.RequiredQty / NULLIF(l.PlannedQty, 0) * (l.GoodQty + l.NgQty) * (1 + t.Pct / 100.0) THEN 'OVER'
           WHEN ISNULL(u.ConsumedQty, 0) < m.RequiredQty / NULLIF(l.PlannedQty, 0) * (l.GoodQty + l.NgQty) * (1 - t.Pct / 100.0) THEN 'UNDER'
           ELSE 'OK'
       END AS ReconStatus
FROM Lot l
JOIN MES.FVN_ProductionOrderMaterial m ON m.ProductionOrderId = l.ProductionOrderId
LEFT JOIN Used u ON u.ProductionOrderId = l.ProductionOrderId AND u.FinishedLotId = l.FinishedMaterialLotId
                AND u.ProductionOrderMaterialId = m.ProductionOrderMaterialId
CROSS JOIN Tol t;
GO

CREATE OR ALTER VIEW MES.vFVN_ProductionLotFgReconciliation
AS
SELECT o.SiteCode, o.OrderNo, o.ProductionOrderId, pl.ProductionLotId, pl.MaterialLotId, o.ProductPartNo,
       ISNULL(pl.FinalGoodQty, pl.GoodQty) AS ProducedGoodQty,
       ISNULL(r.ReceivedQty, 0)            AS ReceivedQty,
       ISNULL(pl.FinalGoodQty, pl.GoodQty) - ISNULL(r.ReceivedQty, 0) AS NotReceivedQty,
       CASE WHEN fin.ProductionLotId IS NULL THEN 'IN_PROGRESS'
            WHEN ISNULL(r.ReceivedQty, 0) = 0 THEN 'NOT_RECEIVED'
            WHEN ISNULL(r.ReceivedQty, 0) < ISNULL(pl.FinalGoodQty, pl.GoodQty) THEN 'PARTIAL'
            WHEN ISNULL(r.ReceivedQty, 0) = ISNULL(pl.FinalGoodQty, pl.GoodQty) THEN 'RECEIVED'
            ELSE 'OVER_RECEIVED' END AS ReconStatus
FROM MES.FVN_ProductionLot pl
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = pl.ProductionOrderId
OUTER APPLY (SELECT TOP (1) x.ProductionLotId
             FROM MES.FVN_ProductionOperationExecution x
             JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId = x.RoutingStepId
             WHERE x.ProductionLotId = pl.ProductionLotId AND s.IsFinalOutput = 1) fin
OUTER APPLY (SELECT SUM(t.Quantity) AS ReceivedQty
             FROM MES.FVN_InventoryTransaction t
             WHERE t.SiteCode = o.SiteCode AND t.MaterialLotId = pl.MaterialLotId
               AND t.MovementType = 'PROD_RECEIPT' AND t.ReferenceType = 'NHAP_TP') r
WHERE pl.IsFinishedProduct = 1;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '217')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('217', N'Production flow completion: guard policy table, FinalGoodQty only at final step, CompletedQty capped, FG receipt lock, reconciliation views');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '217';
GO
