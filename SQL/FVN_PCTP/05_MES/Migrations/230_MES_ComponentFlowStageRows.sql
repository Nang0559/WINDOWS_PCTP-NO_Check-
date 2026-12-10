/*
 Migration 230 - MES CONTROL TOWER "Dong chay linh kien": rows for stages 04-06 that are not tied to a purchase order.
   usp_FVN_ComponentFlow_Grid only lists PO / LotNo rows (by PO OrderDate), but cards 04 (Yeu cau), 05 (Xuat kho) and 06 (Ton)
   are counted for the whole Site by usp_FVN_ComponentFlow_Summary, so clicking them showed an empty grid.
   This migration ADDS a read-only proc MES.usp_FVN_ComponentFlow_StageRows that returns the same columns as the Grid proc (+ SourceKind):
     REQUEST : open demand lines (OPEN / PARTIAL) whose production date is in the range           (SourceKind = DEMAND)
     ISSUE   : POSTED component issues in the range, one row per issue / lot / part                (SourceKind = ISSUE)
     STOCK   : PART / WIP stock of lots that have NO PO lot (ComponentLot); snapshot, not date-filtered (SourceKind = STOCK_NO_PO)
                WIP > 0 => FlowStage STOCK, PART only => FlowStage RECEIPT
   usp_FVN_ComponentFlow_Grid / _Summary are NOT changed, so the warehouse form and role widgets keep their behaviour.
 SQL Server 2016 RTM compatible. Read only: never writes stock.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61600, 'Migration 230 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '229')
    THROW 61601, 'Migration 229 must be applied before 230.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Grid', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Summary', N'P') IS NULL
    THROW 61602, 'MES.usp_FVN_ComponentFlow_Grid / _Summary are missing (082/096).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '230')
    THROW 61603, 'Migration 230 was already applied.', 1;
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
    -- ---------------------------------------------------------------- 03 / 06 STOCK without PO lot
    SELECT CONVERT(bigint, NULL), CONVERT(nvarchar(60), NULL), CONVERT(bigint, NULL), CONVERT(bigint, NULL), s.MaterialLotId,
           CONVERT(nvarchar(200), N'TỒN / ' + ISNULL(ml.LotNo, N'?')),
           CONVERT(nvarchar(100), ml.LotNo), CONVERT(nvarchar(100), s.PartNo), CONVERT(nvarchar(400), ip.[Description]),
           CONVERT(nvarchar(30), @SiteCode), CONVERT(nvarchar(30), NULL), CONVERT(nvarchar(30), NULL), CONVERT(bit, 0),
           CONVERT(decimal(19,6), s.PartOnHandQty + s.WipOnHandQty), CONVERT(nvarchar(40), ISNULL(ip.UnitMeas, N'pcs')),
           CONVERT(decimal(19,6), s.PartOnHandQty + s.WipOnHandQty),
           CONVERT(decimal(19,6), s.PartOnHandQty), CONVERT(decimal(19,6), s.WipOnHandQty),
           CONVERT(decimal(19,6), 0), CONVERT(decimal(19,6), 0),
           CONVERT(date, SYSUTCDATETIME()),
           CONVERT(nvarchar(20), CASE WHEN s.WipOnHandQty > 0 THEN N'STOCK' ELSE N'RECEIPT' END),
           CONVERT(nvarchar(100), CASE WHEN s.WipOnHandQty > 0 THEN N'WIP / Sản xuất' ELSE N'Nhập → Kho PART' END),
           CONVERT(nvarchar(100), N'Tồn không gắn PO'),
           CONVERT(nvarchar(200), CASE WHEN s.WipOnHandQty > 0 THEN N'Tồn WIP chưa tiêu hao' ELSE NULL END),
           CONVERT(nvarchar(50), N'Đang chạy'),
           CONVERT(nvarchar(20), N'STOCK_NO_PO')
    FROM Stock s
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = s.MaterialLotId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = s.PartNo
    WHERE (s.PartOnHandQty > 0 OR s.WipOnHandQty > 0)
      AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl WHERE cl.MaterialLotId = s.MaterialLotId);
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '230')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('230', N'Component flow stage rows for requests, issues and stock without PO');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '230';
GO
