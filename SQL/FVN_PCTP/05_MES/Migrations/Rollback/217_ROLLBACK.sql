/* Rollback of migration 217. Drops the reconciliation views and the guard policy table, restores the 216 trigger and the 216
   text of usp_FVN_ProductionMaterial_Consume / usp_FVN_ProductionOperation_Complete. Run in FVN_PCTP. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61340,N'Rollback 217 chi chay trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='217') THROW 61341,N'Migration 217 chua duoc ap dung.',1;
GO
IF OBJECT_ID(N'MES.vFVN_ProductionLotComponentReconciliation',N'V') IS NOT NULL DROP VIEW MES.vFVN_ProductionLotComponentReconciliation;
IF OBJECT_ID(N'MES.vFVN_ProductionLotFgReconciliation',N'V') IS NOT NULL DROP VIEW MES.vFVN_ProductionLotFgReconciliation;
GO
/* Trigger: bo UPDLOCK,HOLDLOCK (ve dung ban 216). */
IF OBJECT_ID(N'MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced',N'TR') IS NOT NULL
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
/* Consume: bo dong doc chinh sach dung sai (dung sai quay ve 0 nhu 216). */
DECLARE @c nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'));
DECLARE @s int=CHARINDEX(N'SELECT @G216TolPct=ISNULL((SELECT p.NumericValue',@c);
DECLARE @mark nvarchar(40)=N'/*G217Policy*/';
DECLARE @e int=CHARINDEX(@mark,@c);
IF @s>0 AND @e>@s
BEGIN
    SET @c=STUFF(@c,@s,@e+LEN(@mark)-@s,N'');
    SET @c=STUFF(@c,CHARINDEX(N'CREATE',@c),6,N'ALTER');
    EXEC(@c);
END
GO
/* OperationComplete: khoi phuc FinalGoodQty ghi o moi cong doan va CompletedQty khong chan. */
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));
SET @d=REPLACE(@d,N'SET /*G217FinalQty*/ FinalGoodQty=CASE WHEN @NextStepId IS NULL THEN @GoodQty ELSE FinalGoodQty END,FinalNgQty=ISNULL(FinalNgQty,0)+@NgQty',
                  N'SET FinalGoodQty=@GoodQty,FinalNgQty=ISNULL(FinalNgQty,0)+@NgQty');
SET @d=REPLACE(@d,N'CompletedQty=(SELECT /*G217CapPlanned*/ CASE WHEN q.v>o.PlannedQty THEN o.PlannedQty ELSE q.v END FROM (SELECT ISNULL((SELECT SUM(ISNULL(pl3.FinalGoodQty,0))',
                  N'CompletedQty=ISNULL((SELECT SUM(ISNULL(pl3.FinalGoodQty,0))');
SET @d=REPLACE(@d,N's3.IsFinalOutput=1)),0) AS v) q)',N's3.IsFinalOutput=1)),0)');
SET @d=STUFF(@d,CHARINDEX(N'CREATE',@d),6,N'ALTER');
EXEC(@d);
GO
IF OBJECT_ID(N'MES.FVN_ProductionGuardPolicy',N'U') IS NOT NULL DROP TABLE MES.FVN_ProductionGuardPolicy;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='217';
GO
