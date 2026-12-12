/*
 Migration 211: one component purchase order (PO) may carry several ORDER DATES.

 Why: MES.FVN_ComponentPurchaseOrder has ONE OrderDate and the upload (PCTP ComponentPurchaseOrderService.Import) rejected the whole
 file with "PO ... có nhiều OrderDate khác nhau" as soon as rows of the same PurchaseOrderNo carried different OrderDate values.

 Adds / changes (no existing row is modified, no existing object is dropped):
   - MES.FVN_ComponentPurchaseOrderLine.OrderDate (date NULL)       : the order date of that line. NULL = use the header date.
   - backfill of OrderDate from the header for existing lines.
   - MES.FVN_ComponentPoImportLineV2 (table type)                   : FVN_ComponentPoImportLine + OrderDate.
   - MES.usp_FVN_ComponentPO_ImportV2                               : same behaviour as usp_FVN_ComponentPO_Import (043) but takes the
                                                                      per-line OrderDate; header OrderDate = @OrderDate (the app passes MIN of the lines).
   usp_FVN_ComponentPO_Import (043) and its table type stay untouched for old callers.
 SQL Server 2016 RTM compatible (no CREATE OR ALTER). Apply after 210. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59720, 'Migration 211 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210')
    THROW 59721, 'Migration 210 must be registered before 211.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_Import', N'P') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentPurchaseOrderLine', N'U') IS NULL
    THROW 59722, 'Component PO objects of migrations 031 / 043 are missing.', 1;
GO

IF COL_LENGTH(N'MES.FVN_ComponentPurchaseOrderLine', N'OrderDate') IS NULL
    ALTER TABLE MES.FVN_ComponentPurchaseOrderLine ADD OrderDate date NULL;
GO

UPDATE l SET l.OrderDate = h.OrderDate
FROM MES.FVN_ComponentPurchaseOrderLine AS l
JOIN MES.FVN_ComponentPurchaseOrder AS h ON h.PurchaseOrderId = l.PurchaseOrderId
WHERE l.OrderDate IS NULL;
GO

IF TYPE_ID(N'MES.FVN_ComponentPoImportLineV2') IS NULL
    CREATE TYPE MES.FVN_ComponentPoImportLineV2 AS TABLE
    (
        [LineNo] int NOT NULL PRIMARY KEY,
        PartNo nvarchar(100) NOT NULL,
        PartDescription nvarchar(250) NULL,
        OrderQty decimal(18,3) NOT NULL,
        UnitCode nvarchar(20) NULL,
        NeedByDate date NULL,
        OrderDate date NULL
    );
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_ImportV2 AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_ImportV2
    @SiteCode nvarchar(30),
    @PurchaseOrderNo nvarchar(60),
    @SupplierCode nvarchar(60),
    @OrderDate date,                              /* header date: the application passes the earliest OrderDate of the lines */
    @ActorCode nvarchar(100),
    @Lines MES.FVN_ComponentPoImportLineV2 READONLY,
    @Remarks nvarchar(500) = NULL,
    @CorrelationId uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(@SiteCode)));
    SET @PurchaseOrderNo = LTRIM(RTRIM(@PurchaseOrderNo));
    SET @SupplierCode = LTRIM(RTRIM(@SupplierCode));
    IF NULLIF(@SiteCode, N'') IS NULL THROW 54310, 'SiteCode is required.', 1;
    IF NULLIF(@PurchaseOrderNo, N'') IS NULL THROW 54311, 'PurchaseOrderNo is required.', 1;
    IF NULLIF(@SupplierCode, N'') IS NULL THROW 54312, 'SupplierCode is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54314, 'ActorCode is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM @Lines) THROW 54315, 'PO upload has no lines.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE OrderQty <= 0) THROW 54316, 'Order quantity must be greater than 0.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 54317, 'Site is not registered or inactive.', 1;
    IF EXISTS (SELECT 1 FROM @Lines l WHERE NOT EXISTS
               (SELECT 1 FROM IFS.FVN_InventoryPart p WHERE p.SiteCode = @SiteCode AND p.PartNo = l.PartNo))
        THROW 54318, 'A PartNo in the upload does not exist in the IFS part master for this Site.', 1;

    /* Header date: explicit value, else the earliest line date. */
    SET @OrderDate = ISNULL(@OrderDate, (SELECT MIN(OrderDate) FROM @Lines));
    IF @OrderDate IS NULL THROW 54313, 'OrderDate is required.', 1;

    DECLARE @SupplierId5 char(5);
    EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode = @SupplierCode, @SupplierId5 = @SupplierId5 OUTPUT;

    DECLARE @OwnTran bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTran = 1 BEGIN TRANSACTION;
        DECLARE @PoId bigint, @Status varchar(20), @Action nvarchar(80), @FromStatus int;
        SELECT @PoId = PurchaseOrderId, @Status = Status
        FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK)
        WHERE SiteCode = @SiteCode AND PurchaseOrderNo = @PurchaseOrderNo;

        IF @PoId IS NULL
        BEGIN
            INSERT MES.FVN_ComponentPurchaseOrder (SiteCode, PurchaseOrderNo, SupplierCode, SupplierNameSnapshot, OrderDate, Status, Remarks, CreatedBy)
            SELECT @SiteCode, @PurchaseOrderNo, @SupplierCode, s.SupplierName, @OrderDate, 'DRAFT', @Remarks, @ActorCode
            FROM MES.FVN_SupplierIdentity s WHERE s.SupplierCode = @SupplierCode;
            SET @PoId = SCOPE_IDENTITY();
            SET @Action = N'UPLOAD'; SET @FromStatus = NULL;
        END
        ELSE
        BEGIN
            IF @Status <> 'DRAFT'
                THROW 54319, 'PO already exists and is no longer DRAFT; it cannot be replaced by an upload.', 1;
            DELETE FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PoId;
            UPDATE h SET SupplierCode = @SupplierCode, SupplierNameSnapshot = s.SupplierName, OrderDate = @OrderDate,
                   Remarks = @Remarks, UpdatedAtUtc = SYSUTCDATETIME(), UpdatedBy = @ActorCode
            FROM MES.FVN_ComponentPurchaseOrder h
            JOIN MES.FVN_SupplierIdentity s ON s.SupplierCode = @SupplierCode
            WHERE h.PurchaseOrderId = @PoId;
            SET @Action = N'REUPLOAD'; SET @FromStatus = 0;
        END;

        INSERT MES.FVN_ComponentPurchaseOrderLine (PurchaseOrderId, [LineNo], SiteCode, PartNo, PartDescription, OrderQty, UnitCode, NeedByDate, OrderDate)
        SELECT @PoId, l.[LineNo], @SiteCode, l.PartNo, l.PartDescription, l.OrderQty,
               CONVERT(nvarchar(20), ISNULL(l.UnitCode, p.UnitMeas)), l.NeedByDate, ISNULL(l.OrderDate, @OrderDate)
        FROM @Lines l
        JOIN IFS.FVN_InventoryPart p ON p.SiteCode = @SiteCode AND p.PartNo = l.PartNo;

        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, ActorCode, CorrelationId)
        VALUES (@PoId, 'MES_COMPONENT_PO', @FromStatus, 0, @Action, @ActorCode, @CorrelationId);

        IF @OwnTran = 1 COMMIT TRANSACTION;
        SELECT @PoId AS PurchaseOrderId, @PurchaseOrderNo AS PurchaseOrderNo,
               (SELECT COUNT(*) FROM @Lines) AS LineCount, @Action AS ActionName;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 AND @OwnTran = 1 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '211')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('211', N'Component PO: OrderDate per line (one PO may have several order dates) + usp_FVN_ComponentPO_ImportV2');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '211';
GO
