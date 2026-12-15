/*
 Migration 228 - supplier (NCC) make-up delivery for defective components, allocated per defect line.

 Flow covered (kho linh kien dong vai tro "khach hang" doi voi NCC):
   1. Defect line RETURN_SUPPLIER (192: MES.usp_FVN_ComponentNgReturn_Dispose) already issues stock out to the supplier.
   2. Supplier delivers make-up goods in ONE batch for several defects. Goods are received with the existing
      component receipt flow (RECEIPT transaction, new MaterialLot). This migration does NOT post stock.
   3. Each RECEIPT transaction is registered into a make-up batch (RegisterReceipt).
   4. Quantity is allocated to open defect lines of the SAME PartNo (AllocateFifo, or manual Allocate).
      Rules: SUM(allocation) per defect line <= defect qty; SUM(allocation) per receipt <= received qty.
   5. Timeline: MES.vw_FVN_ComponentSupplierReplacementLink (ORIGINAL / REPLACEMENT / PENDING_REPLACEMENT).
      LinkConfidence: EXACT (allocation confirmed) or PENDING_ALLOCATION (received, not allocated yet).

 Does not touch FVN_InventoryBalance / FVN_InventoryTransaction. Allocation rows are voided, never deleted.
 Minimum: SQL Server 2016 RTM, compatibility level 130 (no CREATE OR ALTER, no STRING_AGG).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61400, 'Migration 228 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '227')
    THROW 61401, 'Migration 227 must be applied before 228.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentNgReturnLine', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentNgReturn', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL
    THROW 61402, 'NG return / MaterialLot / InventoryTransaction objects are missing (192, 129, 025).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '228')
    THROW 61403, 'Migration 228 was already applied.', 1;
GO

/* ===================== 1. Tables ===================== */
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementBatch', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentSupplierReplacementBatch
(
    BatchId         bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CompSupReplBatch PRIMARY KEY,
    SiteCode        nvarchar(30)  NOT NULL,
    SupplierCode    nvarchar(60)  NOT NULL,
    DeliveryNoteNo  nvarchar(60)  NOT NULL,           /* so phieu giao hang cua NCC */
    Note            nvarchar(400) NULL,
    CreatedBy       nvarchar(100) NOT NULL,
    CreatedAtUtc    datetime2(3)  NOT NULL CONSTRAINT DF_FVN_CompSupReplBatch_At DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_CompSupReplBatch UNIQUE (SiteCode, SupplierCode, DeliveryNoteNo)
);
GO
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementReceipt', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentSupplierReplacementReceipt
(
    BatchReceiptId       bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CompSupReplReceipt PRIMARY KEY,
    BatchId              bigint        NOT NULL,
    SiteCode             nvarchar(30)  NOT NULL,
    ReceiptTransactionId bigint        NOT NULL,
    PartNo               nvarchar(100) NOT NULL,
    MaterialLotId        bigint        NOT NULL,
    Quantity             decimal(19,6) NOT NULL,
    RegisteredBy         nvarchar(100) NOT NULL,
    RegisteredAtUtc      datetime2(3)  NOT NULL CONSTRAINT DF_FVN_CompSupReplReceipt_At DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_CompSupReplReceipt_Txn UNIQUE (ReceiptTransactionId),
    CONSTRAINT FK_FVN_CompSupReplReceipt_Batch FOREIGN KEY (BatchId) REFERENCES MES.FVN_ComponentSupplierReplacementBatch (BatchId),
    CONSTRAINT FK_FVN_CompSupReplReceipt_Txn FOREIGN KEY (ReceiptTransactionId) REFERENCES MES.FVN_InventoryTransaction (InventoryTransactionId),
    CONSTRAINT FK_FVN_CompSupReplReceipt_Lot FOREIGN KEY (MaterialLotId) REFERENCES MES.FVN_MaterialLot (MaterialLotId),
    CONSTRAINT CK_FVN_CompSupReplReceipt_Qty CHECK (Quantity > 0)
);
GO
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentSupplierReplacementAllocation
(
    AllocationId   bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CompSupReplAlloc PRIMARY KEY,
    SiteCode       nvarchar(30)  NOT NULL,
    BatchReceiptId bigint        NOT NULL,
    NgReturnLineId bigint        NOT NULL,
    Quantity       decimal(19,6) NOT NULL,
    AllocationMode varchar(12)   NOT NULL,            /* FIFO_AUTO | MANUAL */
    CreatedBy      nvarchar(100) NOT NULL,
    CreatedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_FVN_CompSupReplAlloc_At DEFAULT (SYSUTCDATETIME()),
    VoidedAtUtc    datetime2(3)  NULL,
    VoidedBy       nvarchar(100) NULL,
    VoidReason     nvarchar(400) NULL,
    CONSTRAINT FK_FVN_CompSupReplAlloc_Receipt FOREIGN KEY (BatchReceiptId) REFERENCES MES.FVN_ComponentSupplierReplacementReceipt (BatchReceiptId),
    CONSTRAINT FK_FVN_CompSupReplAlloc_Line FOREIGN KEY (NgReturnLineId) REFERENCES MES.FVN_ComponentNgReturnLine (NgReturnLineId),
    CONSTRAINT CK_FVN_CompSupReplAlloc_Qty CHECK (Quantity > 0),
    CONSTRAINT CK_FVN_CompSupReplAlloc_Mode CHECK (AllocationMode IN ('FIFO_AUTO','MANUAL')),
    CONSTRAINT CK_FVN_CompSupReplAlloc_Void CHECK (
        (VoidedAtUtc IS NULL AND VoidedBy IS NULL AND VoidReason IS NULL)
        OR (VoidedAtUtc IS NOT NULL AND VoidedBy IS NOT NULL AND VoidReason IS NOT NULL))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_CompSupReplAlloc_Line' AND object_id = OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation'))
    CREATE INDEX IX_FVN_CompSupReplAlloc_Line ON MES.FVN_ComponentSupplierReplacementAllocation (NgReturnLineId) INCLUDE (Quantity, BatchReceiptId) WHERE VoidedAtUtc IS NULL;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_CompSupReplAlloc_Receipt' AND object_id = OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation'))
    CREATE INDEX IX_FVN_CompSupReplAlloc_Receipt ON MES.FVN_ComponentSupplierReplacementAllocation (BatchReceiptId) INCLUDE (Quantity, NgReturnLineId) WHERE VoidedAtUtc IS NULL;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_CompSupReplReceipt_Batch' AND object_id = OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementReceipt'))
    CREATE INDEX IX_FVN_CompSupReplReceipt_Batch ON MES.FVN_ComponentSupplierReplacementReceipt (BatchId) INCLUDE (SiteCode, PartNo, MaterialLotId, Quantity);
GO

/* ===================== 2. Backstop trigger (caps + matching + immutability) ===================== */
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

/* ===================== 3. Views ===================== */
IF OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementDebt', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentSupplierReplacementDebt;
GO
CREATE VIEW MES.vw_FVN_ComponentSupplierReplacementDebt
AS
SELECT h.SiteCode, h.NgReturnId, h.NgReturnNo, l.NgReturnLineId, l.PartNo, l.MaterialLotId, ml.LotNo, ml.SupplierCode,
       l.Quantity AS ReturnedQty,
       ISNULL(a.Replaced, 0) AS ReplacedQty,
       l.Quantity - ISNULL(a.Replaced, 0) AS OutstandingQty,
       CASE WHEN ISNULL(a.Replaced, 0) = 0 THEN 'OPEN'
            WHEN ISNULL(a.Replaced, 0) < l.Quantity THEN 'PARTIAL'
            ELSE 'CLOSED' END AS DebtStatus,
       l.DispositionAtUtc, l.DispositionTransactionId
FROM MES.FVN_ComponentNgReturnLine l
JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = l.MaterialLotId
OUTER APPLY (SELECT SUM(x.Quantity) AS Replaced
             FROM MES.FVN_ComponentSupplierReplacementAllocation x
             WHERE x.NgReturnLineId = l.NgReturnLineId AND x.VoidedAtUtc IS NULL) a
WHERE l.Disposition = 'RETURN_SUPPLIER' AND h.Status <> 'CANCELLED';
GO

IF OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementLink', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentSupplierReplacementLink;
GO
CREATE VIEW MES.vw_FVN_ComponentSupplierReplacementLink
AS
/* ORIGINAL: lot goc da xuat tra NCC (1 dong / dong NG) */
SELECT d.SiteCode, d.NgReturnId, d.NgReturnLineId, CAST(NULL AS bigint) AS AllocationId,
       CAST('ORIGINAL' AS varchar(24)) AS LinkRole, CAST('EXACT' AS varchar(24)) AS LinkConfidence,
       d.PartNo, d.MaterialLotId, d.LotNo, d.ReturnedQty AS Quantity, d.DispositionAtUtc AS EventAtUtc,
       d.SupplierCode, CAST(NULL AS nvarchar(60)) AS DeliveryNoteNo
FROM MES.vw_FVN_ComponentSupplierReplacementDebt d
UNION ALL
/* REPLACEMENT: lot giao bu, noi ve dung dong loi bang phan bo da xac nhan */
SELECT a.SiteCode, l.NgReturnId, a.NgReturnLineId, a.AllocationId,
       'REPLACEMENT', 'EXACT',
       r.PartNo, r.MaterialLotId, mlr.LotNo, a.Quantity, t.TransactionAtUtc,
       b.SupplierCode, b.DeliveryNoteNo
FROM MES.FVN_ComponentSupplierReplacementAllocation a
JOIN MES.FVN_ComponentSupplierReplacementReceipt r ON r.BatchReceiptId = a.BatchReceiptId
JOIN MES.FVN_ComponentSupplierReplacementBatch b ON b.BatchId = r.BatchId
JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnLineId = a.NgReturnLineId
JOIN MES.FVN_MaterialLot mlr ON mlr.MaterialLotId = r.MaterialLotId
JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId = r.ReceiptTransactionId
WHERE a.VoidedAtUtc IS NULL
UNION ALL
/* PENDING_REPLACEMENT: da nhap giao bu nhung chua phan bo het -> chua noi ve lot goc */
SELECT r.SiteCode, CAST(NULL AS bigint), CAST(NULL AS bigint), CAST(NULL AS bigint),
       'PENDING_REPLACEMENT', 'PENDING_ALLOCATION',
       r.PartNo, r.MaterialLotId, mlr.LotNo, r.Quantity - ISNULL(x.Allocated, 0), t.TransactionAtUtc,
       b.SupplierCode, b.DeliveryNoteNo
FROM MES.FVN_ComponentSupplierReplacementReceipt r
JOIN MES.FVN_ComponentSupplierReplacementBatch b ON b.BatchId = r.BatchId
JOIN MES.FVN_MaterialLot mlr ON mlr.MaterialLotId = r.MaterialLotId
JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId = r.ReceiptTransactionId
OUTER APPLY (SELECT SUM(a.Quantity) AS Allocated FROM MES.FVN_ComponentSupplierReplacementAllocation a
             WHERE a.BatchReceiptId = r.BatchReceiptId AND a.VoidedAtUtc IS NULL) x
WHERE r.Quantity - ISNULL(x.Allocated, 0) > 0;
GO

/* ===================== 4. Procedures ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt
    @SiteCode nvarchar(30), @SupplierCode nvarchar(60), @DeliveryNoteNo nvarchar(60),
    @ReceiptTransactionId bigint, @ActorCode nvarchar(100), @Note nvarchar(400) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@SupplierCode)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@DeliveryNoteNo)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 61420, 'NCC, so phieu giao hang va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int, @BatchId bigint, @ReceiptId bigint, @Part nvarchar(100), @LotId bigint, @Qty decimal(19,6), @LotSupplier nvarchar(60);
        EXEC @Lock = sp_getapplock @Resource = @SiteCode, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000, @DbPrincipal = 'public';
        IF @Lock < 0 THROW 61421, 'Khong lay duoc khoa phan bo giao bu.', 1;

        SELECT @Part = t.PartNo, @LotId = t.MaterialLotId, @Qty = t.Quantity, @LotSupplier = ml.SupplierCode
        FROM MES.FVN_InventoryTransaction t
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = t.MaterialLotId
        WHERE t.InventoryTransactionId = @ReceiptTransactionId AND t.SiteCode = @SiteCode AND t.MovementType = 'RECEIPT';
        IF @Part IS NULL THROW 61422, 'Giao dich phai la RECEIPT cung SiteCode.', 1;
        IF @LotSupplier IS NOT NULL AND @LotSupplier <> @SupplierCode THROW 61423, 'NCC cua lot nhap khong khop NCC khai bao.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentSupplierReplacementReceipt WHERE ReceiptTransactionId = @ReceiptTransactionId)
            THROW 61424, 'Giao dich nhap nay da duoc dang ky giao bu.', 1;

        SELECT @BatchId = BatchId FROM MES.FVN_ComponentSupplierReplacementBatch
        WHERE SiteCode = @SiteCode AND SupplierCode = @SupplierCode AND DeliveryNoteNo = @DeliveryNoteNo;
        IF @BatchId IS NULL
        BEGIN
            INSERT MES.FVN_ComponentSupplierReplacementBatch (SiteCode, SupplierCode, DeliveryNoteNo, Note, CreatedBy)
            VALUES (@SiteCode, @SupplierCode, @DeliveryNoteNo, @Note, @ActorCode);
            SET @BatchId = SCOPE_IDENTITY();
        END
        INSERT MES.FVN_ComponentSupplierReplacementReceipt (BatchId, SiteCode, ReceiptTransactionId, PartNo, MaterialLotId, Quantity, RegisteredBy)
        VALUES (@BatchId, @SiteCode, @ReceiptTransactionId, @Part, @LotId, @Qty, @ActorCode);
        SET @ReceiptId = SCOPE_IDENTITY();
        COMMIT;
        SELECT @BatchId AS BatchId, @ReceiptId AS BatchReceiptId, @Part AS PartNo, @LotId AS MaterialLotId, @Qty AS Quantity;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_Allocate', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Allocate;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Allocate
    @SiteCode nvarchar(30), @BatchReceiptId bigint, @NgReturnLineId bigint, @Quantity decimal(19,6), @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity IS NULL OR @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 61430, 'So luong > 0 va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int, @Id bigint;
        EXEC @Lock = sp_getapplock @Resource = @SiteCode, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000, @DbPrincipal = 'public';
        IF @Lock < 0 THROW 61431, 'Khong lay duoc khoa phan bo giao bu.', 1;
        INSERT MES.FVN_ComponentSupplierReplacementAllocation (SiteCode, BatchReceiptId, NgReturnLineId, Quantity, AllocationMode, CreatedBy)
        VALUES (@SiteCode, @BatchReceiptId, @NgReturnLineId, @Quantity, 'MANUAL', @ActorCode);
        SET @Id = SCOPE_IDENTITY();
        COMMIT;
        SELECT @Id AS AllocationId;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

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
        DECLARE @Lock int, @RcptId bigint, @LineId bigint, @Q decimal(19,6), @N int = 0;
        EXEC @Lock = sp_getapplock @Resource = @SiteCode, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000, @DbPrincipal = 'public';
        IF @Lock < 0 THROW 61441, 'Khong lay duoc khoa phan bo giao bu.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentSupplierReplacementBatch WHERE BatchId = @BatchId AND SiteCode = @SiteCode)
            THROW 61442, 'Khong tim thay dot giao bu.', 1;

        WHILE 1 = 1
        BEGIN
            SET @RcptId = NULL; SET @LineId = NULL; SET @Q = NULL;
            /* Dong loi cu nhat (theo thoi diem xuat tra NCC) duoc bu truoc; chi cung PartNo. */
            SELECT TOP (1) @RcptId = r.BatchReceiptId, @LineId = d.NgReturnLineId,
                   @Q = CASE WHEN rp.Pending < d.OutstandingQty THEN rp.Pending ELSE d.OutstandingQty END
            FROM MES.FVN_ComponentSupplierReplacementReceipt r
            CROSS APPLY (SELECT r.Quantity - ISNULL(SUM(a.Quantity), 0) AS Pending
                         FROM MES.FVN_ComponentSupplierReplacementAllocation a
                         WHERE a.BatchReceiptId = r.BatchReceiptId AND a.VoidedAtUtc IS NULL) rp
            JOIN MES.vw_FVN_ComponentSupplierReplacementDebt d
              ON d.SiteCode = r.SiteCode AND d.PartNo = r.PartNo AND d.OutstandingQty > 0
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

IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_Void', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Void;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Void
    @SiteCode nvarchar(30), @AllocationId bigint, @ActorCode nvarchar(100), @Reason nvarchar(400)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 61450, 'Ly do va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int;
        EXEC @Lock = sp_getapplock @Resource = @SiteCode, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000, @DbPrincipal = 'public';
        IF @Lock < 0 THROW 61451, 'Khong lay duoc khoa phan bo giao bu.', 1;
        UPDATE MES.FVN_ComponentSupplierReplacementAllocation
        SET VoidedAtUtc = SYSUTCDATETIME(), VoidedBy = @ActorCode, VoidReason = @Reason
        WHERE AllocationId = @AllocationId AND SiteCode = @SiteCode AND VoidedAtUtc IS NULL;
        IF @@ROWCOUNT = 0 THROW 61452, 'Khong co dong phan bo dang hieu luc de huy.', 1;
        COMMIT;
        SELECT @AllocationId AS AllocationId;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '228')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('228', N'Supplier make-up delivery batch, receipt registration and per-defect-line allocation');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '228';
GO
