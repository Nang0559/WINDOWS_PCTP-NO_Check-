/* Rollback 222: restore the 214 body of MES.usp_FVN_ComponentPO_LabelData (no TemNo column) and unregister 222. */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59863, 'Rollback 222 may run only in FVN_PCTP.', 1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData
    @PurchaseOrderId bigint,
    @OnlyUnprinted   bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 54520, 'PurchaseOrderId is required.', 1;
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
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '222';
GO
