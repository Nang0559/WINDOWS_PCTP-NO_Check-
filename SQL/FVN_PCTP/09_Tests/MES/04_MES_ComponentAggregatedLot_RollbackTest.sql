/*
 Rollback-only check of migration 221 (aggregated component LOT + numbered tems). Everything runs inside one transaction that is ALWAYS rolled back.
 Uses any existing component PO line (nothing is kept) and a throw-away LotNo that cannot collide with real data. Run on a disposable database.
 Output: PASS lines, or an error naming the failed expectation.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59850, 'Run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '221') THROW 59851, 'Migration 221 is not applied.', 1;

BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @LineId bigint, @Site nvarchar(30), @Part nvarchar(100), @Supplier nvarchar(60);
    SELECT TOP (1) @LineId = l.PurchaseOrderLineId, @Site = l.SiteCode, @Part = l.PartNo, @Supplier = h.SupplierCode
      FROM MES.FVN_ComponentPurchaseOrderLine l JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId = l.PurchaseOrderId
     ORDER BY l.PurchaseOrderLineId;
    IF @LineId IS NULL THROW 59852, 'No component PO line exists to test with.', 1;

    DECLARE @Lot nvarchar(120) = N'991231TESTZZTEST1';
    DECLARE @c1 bigint, @m1 bigint, @t1 int, @c2 bigint, @m2 bigint, @t2 int, @c3 bigint, @m3 bigint, @t3 int;
    DECLARE @d date = '2099-12-31';

    /* 1. Two tems of the same LOT share ONE MaterialLot; tem numbers are 1, 2. */
    EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
         @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 100, @ComponentLotId = @c1 OUTPUT, @MaterialLotId = @m1 OUTPUT, @TemNo = @t1 OUTPUT;
    EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
         @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 50, @ComponentLotId = @c2 OUTPUT, @MaterialLotId = @m2 OUTPUT, @TemNo = @t2 OUTPUT;
    IF @m1 <> @m2 THROW 59853, 'FAIL 1a: tems of one LOT must share one MaterialLot.', 1;
    IF @t1 <> 1 OR @t2 <> 2 THROW 59854, 'FAIL 1b: tem numbers must be 1, 2.', 1;
    IF (SELECT COUNT(*) FROM MES.FVN_MaterialLot WHERE SiteCode = @Site AND PartNo = @Part AND LotNo = @Lot) <> 1 THROW 59855, 'FAIL 1c: exactly one MaterialLot per LOT.', 1;
    IF (SELECT QrPayload FROM MES.FVN_ComponentLot WHERE ComponentLotId = @c2) <> N'FVN1|' + @Lot + N'|2' THROW 59856, 'FAIL 1d: QR format FVN1|LotNo|TemNo.', 1;
    PRINT 'PASS 1: one MaterialLot, numbered tems, QR carries the tem';

    /* 2. A cancelled tem keeps its number: the next tem is 3, never a reuse of 2. */
    UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED' WHERE ComponentLotId = @c2;
    EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
         @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 25, @ComponentLotId = @c3 OUTPUT, @MaterialLotId = @m3 OUTPUT, @TemNo = @t3 OUTPUT;
    IF @t3 <> 3 THROW 59857, 'FAIL 2a: tem number reused after cancel.', 1;
    IF @m3 <> @m1 THROW 59858, 'FAIL 2b: new tem must join the same MaterialLot.', 1;
    PRINT 'PASS 2: tem numbers are never reused';

    /* 3. The same tem can not be created twice (LotNo, TemNo) and a QR identifies exactly one tem. */
    BEGIN TRY
        INSERT MES.FVN_ComponentLot (PurchaseOrderLineId, SiteCode, PartNo, SupplierCode, LotNo, TemNo, LotIssueDate, IssuedQty, QrPayload, MaterialLotId)
        VALUES (@LineId, @Site, @Part, @Supplier, @Lot, 1, @d, 1, N'FVN1|' + @Lot + N'|1', @m1);
        THROW 59859, 'FAIL 3: duplicate (LotNo, TemNo) accepted.', 1;
    END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59859 THROW; END CATCH;
    PRINT 'PASS 3: duplicate tem refused';

    /* 4. Outside a transaction the helper refuses (numbering needs the applock). */
    ROLLBACK TRANSACTION;
    BEGIN TRY
        EXEC MES.usp_FVN_ComponentLot_IssueTem @PurchaseOrderLineId = @LineId, @SiteCode = @Site, @PartNo = @Part, @SupplierCode = @Supplier,
             @LotNo = @Lot, @IssueDate = @d, @IssuedQty = 1, @ComponentLotId = @c1 OUTPUT, @MaterialLotId = @m1 OUTPUT, @TemNo = @t1 OUTPUT;
        THROW 59860, 'FAIL 4: helper ran without a transaction.', 1;
    END TRY
    BEGIN CATCH IF ERROR_NUMBER() = 59860 THROW; END CATCH;
    PRINT 'PASS 4: helper requires a transaction';
    PRINT 'All checks passed; transaction rolled back.';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
