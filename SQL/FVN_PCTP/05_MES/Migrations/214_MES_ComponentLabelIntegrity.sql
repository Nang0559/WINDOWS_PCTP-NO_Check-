/*
 Migration 214: component carton label integrity.

 Why: MES.usp_FVN_ComponentPO_LabelData (061) numbered Stt with ROW_NUMBER() over the NON-cancelled LOTs only, so cancelling one LOT of a PO
 line renumbered every later label: a reprint then showed a different Stt from the label already stuck on the carton. The label also had no
 stable print time (the app used "now", hour only).

 Changes (result set keeps every 061 column and in the same order; new columns are appended):
   - Seq counts every LOT of the PO line (CANCELLED included) and the cancelled ones are filtered afterwards -> Stt of a LOT never changes.
   - + FirstPrintedAtUtc : first INITIAL_PRINT time of the LOT (NULL = never printed) -> reprints show the original print hour.
   - + LotStatus
 usp_FVN_ComponentPO_LabelLog (062) is unchanged: it already returns LoggedLots, which the app now compares with the number of labels printed.
 SQL Server 2016 RTM compatible (stub + ALTER). Apply after 213. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59750, 'Migration 214 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '213')
    THROW 59751, 'Migration 213 must be registered before 214.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelData', N'P') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentLotLabelHistory', N'U') IS NULL
    THROW 59752, 'Component label objects of migrations 031 / 061 are missing.', 1;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData
    @PurchaseOrderId bigint,
    @OnlyUnprinted   bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 54520, 'PurchaseOrderId is required.', 1;
    /* Stt = pack number inside the PO line over EVERY LOT (cancelled included): it never shifts when a LOT is cancelled or only some are printed. */
    ;WITH x AS
    (
        SELECT c.ComponentLotId, c.LotNo, c.QrPayload, c.PartNo, l.PartDescription, c.IssuedQty, c.LotIssueDate, l.[LineNo],
               ROW_NUMBER() OVER (PARTITION BY l.PurchaseOrderLineId ORDER BY c.ComponentLotId) AS Seq,
               h.PurchaseOrderNo, h.SiteCode, h.SupplierCode, h.SupplierNameSnapshot AS SupplierName,
               CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory y
                                  WHERE y.ComponentLotId = c.ComponentLotId AND y.ActionCode = 'INITIAL_PRINT') THEN 1 ELSE 0 END AS IsPrinted,
               (SELECT MIN(y.RequestedAtUtc) FROM MES.FVN_ComponentLotLabelHistory y
                 WHERE y.ComponentLotId = c.ComponentLotId AND y.ActionCode = 'INITIAL_PRINT') AS FirstPrintedAtUtc,
               c.Status AS LotStatus
          FROM MES.FVN_ComponentLot c
          JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
          JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId = l.PurchaseOrderId
         WHERE l.PurchaseOrderId = @PurchaseOrderId
    )
    SELECT * FROM x
     WHERE LotStatus <> 'CANCELLED' AND (@OnlyUnprinted = 0 OR IsPrinted = 0)
     ORDER BY [LineNo], ComponentLotId;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '214')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('214', N'Component carton label: stable Stt (cancelled LOTs counted), FirstPrintedAtUtc');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '214';
GO
