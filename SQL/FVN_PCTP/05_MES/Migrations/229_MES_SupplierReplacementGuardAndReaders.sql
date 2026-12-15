/*
 Migration 229 - supplier make-up delivery: supplier guard, UI readers, RBAC function.
   - Trigger/FIFO now enforce that a defect line's lot supplier equals the make-up batch supplier
     (when MaterialLot.SupplierCode is known). Unknown supplier on the defect lot is not blocked.
   - Reader procs for the warehouse form: ListDebt, ListCandidateReceipts, GetBatch.
   - RBAC function MES.COMPONENT_SUPPLIER_REPLACEMENT (actions: VIEW, CREATE=register receipt,
     CONFIRM=allocate, APPROVE=void). Roles are granted via the role admin screen; nothing is auto-granted.
 Make-up goods are received through the existing PO receipt flow (MES.usp_FVN_ComponentReceipt_Post posts RECEIPT /
 COMPONENT_PO_RECEIPT); this migration never posts stock. SQL Server 2016 RTM compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61500, 'Migration 229 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '228')
    THROW 61501, 'Migration 228 must be applied before 229.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation', N'U') IS NULL
    THROW 61502, 'Supplier replacement tables from 228 are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '229')
    THROW 61503, 'Migration 229 was already applied.', 1;
GO

/* ===================== 1. Trigger with supplier guard (replaces 228 trigger) ===================== */
IF OBJECT_ID(N'MES.TR_FVN_CompSupReplAlloc_Validate', N'TR') IS NOT NULL DROP TRIGGER MES.TR_FVN_CompSupReplAlloc_Validate;
GO
CREATE TRIGGER MES.TR_FVN_CompSupReplAlloc_Validate ON MES.FVN_ComponentSupplierReplacementAllocation
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM deleted) AND NOT EXISTS (SELECT 1 FROM inserted)
        THROW 61410, 'Khong xoa dong phan bo giao bu; dung usp_FVN_ComponentSupplierReplacement_Void.', 1;
    IF EXISTS (SELECT 1 FROM deleted) AND EXISTS (SELECT 1 FROM inserted)
       AND (UPDATE(Quantity) OR UPDATE(NgReturnLineId) OR UPDATE(BatchReceiptId) OR UPDATE(SiteCode) OR UPDATE(AllocationMode))
        THROW 61411, 'Dong phan bo giao bu la bat bien; chi duoc Void.', 1;

    IF EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
    BEGIN
        IF EXISTS
        (
            SELECT 1
            FROM inserted i
            JOIN MES.FVN_ComponentSupplierReplacementReceipt r ON r.BatchReceiptId = i.BatchReceiptId
            JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnLineId = i.NgReturnLineId
            JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
            WHERE i.VoidedAtUtc IS NULL
              AND (r.SiteCode <> i.SiteCode OR h.SiteCode <> i.SiteCode OR r.PartNo <> l.PartNo OR l.Disposition IS NULL OR l.Disposition <> 'RETURN_SUPPLIER')
        )
            THROW 61412, 'Phan bo phai cung SiteCode, cung PartNo va dong loi phai co huong xu ly RETURN_SUPPLIER.', 1;

        IF EXISTS
        (
            SELECT 1
            FROM inserted i
            JOIN MES.FVN_ComponentSupplierReplacementReceipt r ON r.BatchReceiptId = i.BatchReceiptId
            JOIN MES.FVN_ComponentSupplierReplacementBatch b ON b.BatchId = r.BatchId
            JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnLineId = i.NgReturnLineId
            JOIN MES.FVN_MaterialLot mlo ON mlo.MaterialLotId = l.MaterialLotId
            WHERE i.VoidedAtUtc IS NULL AND mlo.SupplierCode IS NOT NULL AND mlo.SupplierCode <> b.SupplierCode
        )
            THROW 61415, 'NCC cua lot loi khong khop NCC cua dot giao bu.', 1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_ComponentNgReturnLine l
            WHERE l.NgReturnLineId IN (SELECT NgReturnLineId FROM inserted)
              AND l.Quantity < (SELECT ISNULL(SUM(a.Quantity), 0) FROM MES.FVN_ComponentSupplierReplacementAllocation a
                                WHERE a.NgReturnLineId = l.NgReturnLineId AND a.VoidedAtUtc IS NULL)
        )
            THROW 61413, 'Tong so luong phan bo vuot so luong loi cua dong NG.', 1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_ComponentSupplierReplacementReceipt r
            WHERE r.BatchReceiptId IN (SELECT BatchReceiptId FROM inserted)
              AND r.Quantity < (SELECT ISNULL(SUM(a.Quantity), 0) FROM MES.FVN_ComponentSupplierReplacementAllocation a
                                WHERE a.BatchReceiptId = r.BatchReceiptId AND a.VoidedAtUtc IS NULL)
        )
            THROW 61414, 'Tong so luong phan bo vuot so luong da nhap giao bu.', 1;
    END
END
GO

/* ===================== 2. FIFO honours the batch supplier ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo
    @SiteCode nvarchar(30), @BatchId bigint, @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 61440, 'Nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int, @RcptId bigint, @LineId bigint, @Q decimal(19,6), @N int = 0, @Supplier nvarchar(60);
        EXEC @Lock = sp_getapplock @Resource = @SiteCode, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000, @DbPrincipal = 'public';
        IF @Lock < 0 THROW 61441, 'Khong lay duoc khoa phan bo giao bu.', 1;
        SELECT @Supplier = SupplierCode FROM MES.FVN_ComponentSupplierReplacementBatch WHERE BatchId = @BatchId AND SiteCode = @SiteCode;
        IF @Supplier IS NULL THROW 61442, 'Khong tim thay dot giao bu.', 1;

        WHILE 1 = 1
        BEGIN
            SET @RcptId = NULL; SET @LineId = NULL; SET @Q = NULL;
            /* Dong loi cu nhat (theo thoi diem xuat tra NCC) duoc bu truoc; cung PartNo va cung NCC. */
            SELECT TOP (1) @RcptId = r.BatchReceiptId, @LineId = d.NgReturnLineId,
                   @Q = CASE WHEN rp.Pending < d.OutstandingQty THEN rp.Pending ELSE d.OutstandingQty END
            FROM MES.FVN_ComponentSupplierReplacementReceipt r
            CROSS APPLY (SELECT r.Quantity - ISNULL(SUM(a.Quantity), 0) AS Pending
                         FROM MES.FVN_ComponentSupplierReplacementAllocation a
                         WHERE a.BatchReceiptId = r.BatchReceiptId AND a.VoidedAtUtc IS NULL) rp
            JOIN MES.vw_FVN_ComponentSupplierReplacementDebt d
              ON d.SiteCode = r.SiteCode AND d.PartNo = r.PartNo AND d.OutstandingQty > 0
             AND (d.SupplierCode IS NULL OR d.SupplierCode = @Supplier)
            WHERE r.BatchId = @BatchId AND r.SiteCode = @SiteCode AND rp.Pending > 0
            ORDER BY r.BatchReceiptId, d.DispositionAtUtc, d.NgReturnLineId;
            IF @RcptId IS NULL BREAK;

            INSERT MES.FVN_ComponentSupplierReplacementAllocation (SiteCode, BatchReceiptId, NgReturnLineId, Quantity, AllocationMode, CreatedBy)
            VALUES (@SiteCode, @RcptId, @LineId, @Q, 'FIFO_AUTO', @ActorCode);
            SET @N += 1;
        END
        COMMIT;
        SELECT @N AS AllocationsCreated;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* ===================== 3. Reader procedures for the warehouse form ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_ListDebt', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListDebt;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListDebt
    @SiteCode nvarchar(30), @SupplierCode nvarchar(60) = NULL, @OpenOnly bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.NgReturnId, d.NgReturnNo, d.NgReturnLineId, d.PartNo, d.MaterialLotId, d.LotNo, d.SupplierCode,
           d.ReturnedQty, d.ReplacedQty, d.OutstandingQty, d.DebtStatus, d.DispositionAtUtc
    FROM MES.vw_FVN_ComponentSupplierReplacementDebt d
    WHERE d.SiteCode = @SiteCode
      AND (@SupplierCode IS NULL OR d.SupplierCode = @SupplierCode)
      AND (@OpenOnly = 0 OR d.OutstandingQty > 0)
    ORDER BY d.DispositionAtUtc, d.NgReturnLineId;
END
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts
    @SiteCode nvarchar(30), @SupplierCode nvarchar(60), @SinceUtc datetime2(3) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @From datetime2(3) = ISNULL(@SinceUtc, DATEADD(DAY, -60, SYSUTCDATETIME()));
    /* Chi liet ke phieu nhap RECEIPT cua dung NCC, chua dang ky, va PartNo dang con no giao bu. */
    SELECT t.InventoryTransactionId AS ReceiptTransactionId, t.PartNo, t.MaterialLotId, ml.LotNo, ml.SupplierCode,
           t.Quantity, t.UomCode, t.ReferenceNo, t.TransactionAtUtc
    FROM MES.FVN_InventoryTransaction t
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = t.MaterialLotId
    WHERE t.SiteCode = @SiteCode AND t.MovementType = 'RECEIPT' AND ml.SupplierCode = @SupplierCode
      AND t.TransactionAtUtc >= @From
      AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentSupplierReplacementReceipt rr WHERE rr.ReceiptTransactionId = t.InventoryTransactionId)
      AND EXISTS (SELECT 1 FROM MES.vw_FVN_ComponentSupplierReplacementDebt d
                  WHERE d.SiteCode = t.SiteCode AND d.PartNo = t.PartNo AND d.OutstandingQty > 0
                    AND (d.SupplierCode IS NULL OR d.SupplierCode = ml.SupplierCode))
    ORDER BY t.TransactionAtUtc DESC, t.InventoryTransactionId DESC;
END
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_GetBatch', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_GetBatch;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_GetBatch
    @SiteCode nvarchar(30), @SupplierCode nvarchar(60), @DeliveryNoteNo nvarchar(60)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @BatchId bigint;
    SELECT @BatchId = BatchId FROM MES.FVN_ComponentSupplierReplacementBatch
    WHERE SiteCode = @SiteCode AND SupplierCode = @SupplierCode AND DeliveryNoteNo = @DeliveryNoteNo;

    /* Bang 0: dot giao bu (rong neu chua co). */
    SELECT b.BatchId, b.SupplierCode, b.DeliveryNoteNo, b.Note, b.CreatedBy, b.CreatedAtUtc
    FROM MES.FVN_ComponentSupplierReplacementBatch b WHERE b.BatchId = @BatchId;

    /* Bang 1: cac dong nhap trong dot, kem so da phan bo / con cho phan bo. */
    SELECT r.BatchReceiptId, r.ReceiptTransactionId, r.PartNo, r.MaterialLotId, ml.LotNo, r.Quantity,
           ISNULL(x.Allocated, 0) AS AllocatedQty, r.Quantity - ISNULL(x.Allocated, 0) AS PendingQty
    FROM MES.FVN_ComponentSupplierReplacementReceipt r
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = r.MaterialLotId
    OUTER APPLY (SELECT SUM(a.Quantity) AS Allocated FROM MES.FVN_ComponentSupplierReplacementAllocation a
                 WHERE a.BatchReceiptId = r.BatchReceiptId AND a.VoidedAtUtc IS NULL) x
    WHERE r.BatchId = @BatchId
    ORDER BY r.BatchReceiptId;

    /* Bang 2: cac dong phan bo (ke ca da huy) cua dot. */
    SELECT a.AllocationId, a.BatchReceiptId, a.NgReturnLineId, h.NgReturnNo, l.PartNo, mlo.LotNo AS OriginalLotNo,
           mlr.LotNo AS ReplacementLotNo, a.Quantity, a.AllocationMode, a.CreatedBy, a.CreatedAtUtc,
           a.VoidedAtUtc, a.VoidedBy, a.VoidReason
    FROM MES.FVN_ComponentSupplierReplacementAllocation a
    JOIN MES.FVN_ComponentSupplierReplacementReceipt r ON r.BatchReceiptId = a.BatchReceiptId
    JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnLineId = a.NgReturnLineId
    JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
    JOIN MES.FVN_MaterialLot mlo ON mlo.MaterialLotId = l.MaterialLotId
    JOIN MES.FVN_MaterialLot mlr ON mlr.MaterialLotId = r.MaterialLotId
    WHERE r.BatchId = @BatchId
    ORDER BY a.AllocationId;
END
GO

/* ===================== 4. RBAC function ===================== */
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.COMPONENT_SUPPLIER_REPLACEMENT')
    INSERT SEC.FunctionCatalog (FunctionCode, ModuleCode, FunctionName, SortOrder)
    VALUES ('MES.COMPONENT_SUPPLIER_REPLACEMENT', 'MES', N'Đăng ký nhập giao bù NCC và phân bổ vào dòng hàng lỗi', 86);
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '229')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('229', N'Supplier replacement supplier guard, UI readers and RBAC function');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '229';
GO
