/*
 Rollback-only check of migration 224 (received tem = sealed carton). One transaction, ALWAYS rolled back. Run on a disposable database.
 Uses any existing component PO line and a throw-away LotNo.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59900, 'Run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224') THROW 59901, 'Migration 224 is not applied.', 1;

BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @LineId bigint, @Site nvarchar(30), @Part nvarchar(100), @Supplier nvarchar(60);
    SELECT TOP (1) @LineId = l.PurchaseOrderLineId, @Site = l.SiteCode, @Part = l.PartNo, @Supplier = h.SupplierCode
      FROM MES.FVN_ComponentPurchaseOrderLine l JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId = l.PurchaseOrderId
     ORDER BY l.PurchaseOrderLineId;
    IF @LineId IS NULL THROW 59902, 'No component PO line exists to test with.', 1;

    DECLARE @Lot nvarchar(120) = N'991231TESTZZTEST2', @d date = '2099-12-31';
    DECLARE @c1 bigint, @m1 bigint, @t1 int, @c2 bigint, @m2 bigint, @t2 int;
    EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
         @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 100, @ComponentLotId = @c1 OUTPUT, @MaterialLotId = @m1 OUTPUT, @TemNo = @t1 OUTPUT;
    EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
         @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 50, @ComponentLotId = @c2 OUTPUT, @MaterialLotId = @m2 OUTPUT, @TemNo = @t2 OUTPUT;
    DECLARE @Qr1 nvarchar(500) = N'FVN1|' + @Lot + N'|1', @Qr2 nvarchar(500) = N'FVN1|' + @Lot + N'|2';

    /* 1. Receiving the first tem creates ONE sealed carton whose QR is the tem QR. */
    EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId = @c1, @Quantity = 40, @Actor = N'TEST';
    IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnit WHERE QrPayload = @Qr1 AND HandlingUnitStatus = 'SEALED' AND SiteCode = @Site) <> 1
        THROW 59903, 'FAIL 1a: tem carton missing or not SEALED.', 1;
    IF (SELECT c.PackedQty FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId WHERE h.QrPayload = @Qr1) <> 40
        THROW 59904, 'FAIL 1b: PackedQty must equal the received quantity.', 1;
    PRINT 'PASS 1: tem -> sealed carton with the tem QR';

    /* 2. A second partial receipt of the same tem accumulates in the same carton. */
    EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId = @c1, @Quantity = 60, @Actor = N'TEST';
    IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnit WHERE QrPayload = @Qr1) <> 1 THROW 59905, 'FAIL 2a: a second carton was created.', 1;
    IF (SELECT c.PackedQty FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId WHERE h.QrPayload = @Qr1) <> 100
        THROW 59906, 'FAIL 2b: PackedQty must accumulate to 100.', 1;
    PRINT 'PASS 2: partial receipts accumulate';

    /* 3. Two tems of one LOT = two cartons, same MaterialLot, own quantities. */
    EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId = @c2, @Quantity = 50, @Actor = N'TEST';
    IF (SELECT COUNT(DISTINCT h.HandlingUnitId) FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
         WHERE c.MaterialLotId = @m1 AND h.QrPayload IN (@Qr1, @Qr2)) <> 2 THROW 59907, 'FAIL 3: each tem needs its own carton.', 1;
    PRINT 'PASS 3: one carton per tem, same LOT';

    /* 4. The carton is found by the issue resolver data source (by QR, SEALED) and has the full quantity not yet issued. */
    IF (SELECT PartNotIssuedQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE QrPayload = @Qr2) <> 50
        THROW 59908, 'FAIL 4: tem carton must show its full quantity as not yet issued.', 1;
    PRINT 'PASS 4: balance view sees the tem carton';

    /* 5. Outside a transaction the helper refuses. */
    ROLLBACK TRANSACTION;
    BEGIN TRY
        EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId = @c1, @Quantity = 1, @Actor = N'TEST';
        THROW 59909, 'FAIL 5: helper ran without a transaction.', 1;
    END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59909 THROW; END CATCH;
    PRINT 'PASS 5: helper requires a transaction';
    PRINT 'All checks passed; transaction rolled back.';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
