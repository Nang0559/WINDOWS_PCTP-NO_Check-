/*
 Migration 222: component carton label data returns the tem number (TemNo) of the numbered tem inside the aggregated LOT.

 Why: since 221 many tems share one LOT (LotNo = yyMMdd + SupplierId5 + ItemId5). The label showed LotNo and Stt (pack number inside the PO line),
      so a reader could not tell tem 3 of the LOT from tem 4. The label now prints LotNo-TemNo (built in C# from the new TemNo column);
      the QR keeps FVN1|LotNo|TemNo. Legacy tems (LotNo already ends with -K) keep printing their LotNo unchanged.
 Changes: MES.usp_FVN_ComponentPO_LabelData (214 body) + c.TemNo after LotNo. Nothing else. SQL Server 2016 compatible. Apply after 221. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59860, 'Migration 222 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '221')
    THROW 59861, 'Migration 221 must be registered before 222.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelData', N'P') IS NULL OR COL_LENGTH(N'MES.FVN_ComponentLot', N'TemNo') IS NULL
    THROW 59862, 'usp_FVN_ComponentPO_LabelData or ComponentLot.TemNo (migration 221) is missing.', 1;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData
    @PurchaseOrderId bigint,
    @OnlyUnprinted   bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 54520, 'PurchaseOrderId is required.', 1;
    /* Stt = pack number inside the PO line over EVERY LOT (cancelled included): it never shifts when a LOT is cancelled or only some are printed.
       TemNo = number of the tem inside its LOT (continuous across PO lines / re-issues, never reused). */
    ;WITH x AS
    (
        SELECT c.ComponentLotId, c.LotNo, c.TemNo, c.QrPayload, c.PartNo, l.PartDescription, c.IssuedQty, c.LotIssueDate, l.[LineNo],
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

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '222')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('222', N'Component carton label data returns TemNo (label prints LotNo-TemNo)');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '222';
GO
