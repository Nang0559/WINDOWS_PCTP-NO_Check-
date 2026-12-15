/*
 Migration 231 - MES CONTROL TOWER "Dong chay linh kien": card 06 (Ton LotNo) now lists EVERY stock lot, not only lots without a PO.
   Replaces MES.usp_FVN_ComponentFlow_StageRows from 230 (230 stays as shipped; 231 can also be applied when 230 was not run).
   Why: card 06 = PART + WIP on-hand for the whole Site (usp_FVN_ComponentFlow_Summary). 230 only listed lots that have no PO lot, and the Grid proc only
   lists POs whose OrderDate is in the date range, so stock of older POs was invisible ("14.8K pcs" but an empty grid).
   Changes vs 230 (REQUEST and ISSUE branches are unchanged):
     STOCK : one row per MaterialLot with PART/WIP on-hand, FlowStage = STOCK for PART-only and WIP lots alike (card 06 = PART + WIP),
             with PO number / part / PART qty / WIP qty. A lot is skipped only when the Grid proc already shows it at stage STOCK
             (PO in range, issued, nothing left at PART) so the footer total of stage 06 reconciles with the card.
             SourceKind = STOCK_PO (lot has a PO lot) or STOCK_NO_PO. PurchaseOrderId / ComponentLotId stay NULL so PO/lot counters of cards 01-03 are not affected.
 SQL Server 2016 RTM compatible. Read only.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61620, 'Migration 231 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '229')
    THROW 61621, 'Migration 229 must be applied before 231.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Grid', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Summary', N'P') IS NULL
    THROW 61622, 'MES.usp_FVN_ComponentFlow_Grid / _Summary are missing (082/096).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '231')
    THROW 61623, 'Migration 231 was already applied.', 1;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentFlow_StageRows', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentFlow_StageRows
    @SiteCode nvarchar(30),
    @FromDate date = NULL,
    @ToDate   date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55240, 'SiteCode is required.', 1;

    ;WITH Stock AS
    (
        SELECT b.MaterialLotId, b.PartNo,
               SUM(CASE WHEN la.AreaCode = 'PART' AND b.StockState = 'AVAILABLE' THEN b.OnHandQty ELSE 0 END) AS PartOnHandQty,
               SUM(CASE WHEN la.AreaCode = 'WIP'  THEN b.OnHandQty ELSE 0 END) AS WipOnHandQty
        FROM MES.FVN_InventoryBalance b
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCount = 1
        WHERE b.SiteCode = @SiteCode AND b.StockState IN ('AVAILABLE', 'WIP')
        GROUP BY b.MaterialLotId, b.PartNo
    ),
    Req AS
    (
        SELECT h.ComponentDemandId, dl.ComponentDemandLineId, dl.ComponentPartNo AS PartNo, dl.UomCode,
               dl.NetRequiredQty, dl.IssuedQty, dl.PartAvailableQty,
               CONVERT(date, ISNULL(pl.ProductionDate, pp.PlanDate)) AS NeedDate
        FROM MES.FVN_ComponentDemandHeader h
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
        JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = h.ProductionPlanLineId
        JOIN MES.FVN_ProductionPlan pp ON pp.ProductionPlanId = pl.ProductionPlanId
        WHERE h.SiteCode = @SiteCode AND h.Status IN ('OPEN', 'PARTIAL')
          AND dl.NetRequiredQty - dl.IssuedQty > 0
          AND (@FromDate IS NULL OR ISNULL(pl.ProductionDate, pp.PlanDate) >= @FromDate)
          AND (@ToDate   IS NULL OR ISNULL(pl.ProductionDate, pp.PlanDate) <= @ToDate)
    ),
    Iss AS
    (
        SELECT i.ComponentIssueId, i.IssueNo, il.MaterialLotId, il.PartNo,
               SUM(il.Quantity) AS IssuedQty, MAX(i.IssuedAtUtc) AS IssuedAtUtc
        FROM MES.FVN_ComponentIssue i
        JOIN MES.FVN_ComponentIssueLine il ON il.ComponentIssueId = i.ComponentIssueId
        WHERE i.SiteCode = @SiteCode AND i.Status = 'POSTED'
          AND (@FromDate IS NULL OR CONVERT(date, i.IssuedAtUtc) >= @FromDate)
          AND (@ToDate   IS NULL OR CONVERT(date, i.IssuedAtUtc) <= @ToDate)
        GROUP BY i.ComponentIssueId, i.IssueNo, il.MaterialLotId, il.PartNo
    )
    -- ---------------------------------------------------------------- 04 REQUEST
    SELECT CONVERT(bigint, NULL) AS PurchaseOrderId, CONVERT(nvarchar(60), NULL) AS PurchaseOrderNo,
           CONVERT(bigint, NULL) AS PurchaseOrderLineId, CONVERT(bigint, NULL) AS ComponentLotId, CONVERT(bigint, NULL) AS MaterialLotId,
           CONVERT(nvarchar(200), N'YC #' + CONVERT(nvarchar(20), r.ComponentDemandId) + N' / ' + r.PartNo) AS PoLotKey,
           CONVERT(nvarchar(100), NULL) AS LotNo, CONVERT(nvarchar(100), r.PartNo) AS PartNo,
           CONVERT(nvarchar(400), ip.[Description]) AS PartDescription, CONVERT(nvarchar(30), @SiteCode) AS SiteCode,
           CONVERT(nvarchar(30), NULL) AS PoStatus, CONVERT(nvarchar(30), NULL) AS LotStatus, CONVERT(bit, 0) AS IsPrinted,
           CONVERT(decimal(19,6), r.NetRequiredQty) AS Qty, CONVERT(nvarchar(40), r.UomCode) AS UnitCode,
           CONVERT(decimal(19,6), r.IssuedQty) AS ReceivedQty,
           CONVERT(decimal(19,6), r.PartAvailableQty) AS PartOnHandQty, CONVERT(decimal(19,6), 0) AS WipOnHandQty,
           CONVERT(decimal(19,6), r.IssuedQty) AS IssuedToWipQty,
           CONVERT(decimal(19,6), r.NetRequiredQty - r.IssuedQty) AS DemandOutstandingQty,
           r.NeedDate AS TransactionDate, CONVERT(nvarchar(20), N'REQUEST') AS FlowStage,
           CONVERT(nvarchar(100), N'Kho PART → Yêu cầu SX') AS LocationText,
           CONVERT(nvarchar(100), CASE WHEN r.PartAvailableQty >= r.NetRequiredQty - r.IssuedQty
                                       THEN N'Đủ hàng, chờ xuất' ELSE N'Thiếu linh kiện' END) AS MaterialStatus,
           CONVERT(nvarchar(200), CASE WHEN r.PartAvailableQty < r.NetRequiredQty - r.IssuedQty
                                       THEN N'Thiếu linh kiện cho yêu cầu SX' ELSE NULL END) AS Warning,
           CONVERT(nvarchar(50), CASE WHEN r.IssuedQty > 0 THEN N'Đang chạy' ELSE N'Chờ xử lý' END) AS StatusText,
           CONVERT(nvarchar(20), N'DEMAND') AS SourceKind
    FROM Req r
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = r.PartNo

    UNION ALL
    -- ---------------------------------------------------------------- 05 ISSUE
    SELECT CONVERT(bigint, NULL), CONVERT(nvarchar(60), NULL), CONVERT(bigint, NULL), CONVERT(bigint, NULL), x.MaterialLotId,
           CONVERT(nvarchar(200), N'PX ' + x.IssueNo + N' / ' + ISNULL(ml.LotNo, N'?')),
           CONVERT(nvarchar(100), ml.LotNo), CONVERT(nvarchar(100), x.PartNo), CONVERT(nvarchar(400), ip.[Description]),
           CONVERT(nvarchar(30), @SiteCode), CONVERT(nvarchar(30), NULL), CONVERT(nvarchar(30), NULL), CONVERT(bit, 0),
           CONVERT(decimal(19,6), x.IssuedQty), CONVERT(nvarchar(40), ISNULL(ip.UnitMeas, N'pcs')),
           CONVERT(decimal(19,6), x.IssuedQty),
           CONVERT(decimal(19,6), ISNULL(s.PartOnHandQty, 0)), CONVERT(decimal(19,6), ISNULL(s.WipOnHandQty, 0)),
           CONVERT(decimal(19,6), x.IssuedQty), CONVERT(decimal(19,6), 0),
           CONVERT(date, x.IssuedAtUtc), CONVERT(nvarchar(20), N'ISSUE'),
           CONVERT(nvarchar(100), N'Kho PART → WIP'),
           CONVERT(nvarchar(100), N'Đã xuất ' + CONVERT(nvarchar(40), CONVERT(decimal(19,3), x.IssuedQty))),
           CONVERT(nvarchar(200), CASE WHEN ISNULL(s.WipOnHandQty, 0) > 0 THEN N'Tồn WIP chưa tiêu hao' ELSE NULL END),
           CONVERT(nvarchar(50), CASE WHEN ISNULL(s.WipOnHandQty, 0) > 0 THEN N'Đang chạy' ELSE N'Hoàn thành' END),
           CONVERT(nvarchar(20), N'ISSUE')
    FROM Iss x
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = x.MaterialLotId
    LEFT JOIN Stock s ON s.MaterialLotId = x.MaterialLotId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = x.PartNo

    UNION ALL
    -- ---------------------------------------------------------------- 06 STOCK (all lots, PART + WIP)
    SELECT CONVERT(bigint, NULL), CONVERT(nvarchar(60), po1.PurchaseOrderNo), CONVERT(bigint, NULL), CONVERT(bigint, NULL), s.MaterialLotId,
           CONVERT(nvarchar(200), CASE WHEN po1.PurchaseOrderNo IS NULL THEN N'TỒN / ' + ISNULL(ml.LotNo, N'?')
                                       ELSE po1.PurchaseOrderNo + N' / ' + ISNULL(ml.LotNo, N'?') END),
           CONVERT(nvarchar(100), ml.LotNo), CONVERT(nvarchar(100), s.PartNo), CONVERT(nvarchar(400), ip.[Description]),
           CONVERT(nvarchar(30), @SiteCode), CONVERT(nvarchar(30), NULL), CONVERT(nvarchar(30), NULL), CONVERT(bit, 0),
           CONVERT(decimal(19,6), s.PartOnHandQty + s.WipOnHandQty), CONVERT(nvarchar(40), ISNULL(ip.UnitMeas, N'pcs')),
           CONVERT(decimal(19,6), s.PartOnHandQty + s.WipOnHandQty),
           CONVERT(decimal(19,6), s.PartOnHandQty), CONVERT(decimal(19,6), s.WipOnHandQty),
           CONVERT(decimal(19,6), 0), CONVERT(decimal(19,6), 0),
           CONVERT(date, SYSUTCDATETIME()),
           CONVERT(nvarchar(20), N'STOCK'),
           CONVERT(nvarchar(100), CASE WHEN s.PartOnHandQty > 0 AND s.WipOnHandQty > 0 THEN N'Kho PART + WIP'
                                       WHEN s.WipOnHandQty > 0 THEN N'WIP / Sản xuất' ELSE N'Kho PART' END),
           CONVERT(nvarchar(100), N'PART ' + CONVERT(nvarchar(40), CONVERT(decimal(19,0), s.PartOnHandQty))
                                  + N' | WIP ' + CONVERT(nvarchar(40), CONVERT(decimal(19,0), s.WipOnHandQty))),
           CONVERT(nvarchar(200), CASE WHEN s.WipOnHandQty > 0 THEN N'Tồn WIP chưa tiêu hao' ELSE NULL END),
           CONVERT(nvarchar(50), N'Đang chạy'),
           CONVERT(nvarchar(20), CASE WHEN po1.PurchaseOrderNo IS NULL THEN N'STOCK_NO_PO' ELSE N'STOCK_PO' END)
    FROM Stock s
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = s.MaterialLotId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = s.PartNo
    OUTER APPLY
    (
        SELECT TOP (1) po.PurchaseOrderNo
        FROM MES.FVN_ComponentLot cl
        JOIN MES.FVN_ComponentPurchaseOrderLine pol ON pol.PurchaseOrderLineId = cl.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pol.PurchaseOrderId
        WHERE cl.MaterialLotId = s.MaterialLotId AND cl.Status <> 'CANCELLED'
        ORDER BY cl.ComponentLotId
    ) po1
    WHERE (s.PartOnHandQty > 0 OR s.WipOnHandQty > 0)
      -- skip lots the Grid proc already lists at stage STOCK (PO in range, issued, nothing left at PART)
      AND NOT
      (
          s.PartOnHandQty <= 0
          AND EXISTS (SELECT 1 FROM MES.FVN_ComponentIssueLine il
                      JOIN MES.FVN_ComponentIssue i ON i.ComponentIssueId = il.ComponentIssueId AND i.Status = 'POSTED'
                      WHERE il.MaterialLotId = s.MaterialLotId AND i.SiteCode = @SiteCode)
          AND EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl
                      JOIN MES.FVN_ComponentPurchaseOrderLine pol ON pol.PurchaseOrderLineId = cl.PurchaseOrderLineId
                      JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pol.PurchaseOrderId
                      WHERE cl.MaterialLotId = s.MaterialLotId AND cl.Status <> 'CANCELLED'
                        AND po.SiteCode = @SiteCode AND po.Status <> 'CANCELLED'
                        AND (@FromDate IS NULL OR po.OrderDate >= @FromDate)
                        AND (@ToDate   IS NULL OR po.OrderDate <= @ToDate))
      );
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '231')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('231', N'Component flow stage rows: stock detail for card 06 (all lots)');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '231';
GO
