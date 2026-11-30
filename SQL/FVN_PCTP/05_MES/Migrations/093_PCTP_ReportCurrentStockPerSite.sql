/*
 Migration 093: dbo.usp_FVN_Report_CurrentStock  (replaces B7R2_FCC.sp_GetCurrentStockStatus) - SITE-SCOPED.

 Source file kept for review: 06_Programmability/Procedures/Report/usp_FVN_Report_CurrentStock.sql (it was never part of the ordered chain).
 Differences from that file (all are Site corrections, output columns/order are IDENTICAL to the legacy procedure):
   * @SiteCode is REQUIRED (no default, fail-closed) and must be an active dbo.FVN_PCTPSite.
   * vFVN_STOCKTP, FVN_SlotLot, FVN_Slot, FVN_Rack, FVN_Warehouse are filtered / joined on SiteCode. The previous file joined
     Slot/Rack/Warehouse on SlotId/RackId/WarehouseId only, but their keys are (SiteCode, Id) since migration 014, so with
     two Sites it could attach a slot of the wrong Site.
   * The 13-character LOT root rule (LEFT(LOT,13) must map to ONE physical LOT) is evaluated inside the requested Site only.
 Read-only. SQL Server 2016 (no CREATE OR ALTER needed). Re-runnable (drops and recreates the procedure).
 Rollback: DROP PROCEDURE dbo.usp_FVN_Report_CurrentStock;  DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '093';
 C# caller: CurrentStockRepository passes @SiteCode (same commit).
 Apply after 092.
*/
SET NOCOUNT ON;
GO
DECLARE @missing nvarchar(max) = N'';
IF DB_NAME() <> N'FVN_PCTP'
    SET @missing += N' [database must be FVN_PCTP]';
ELSE IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    SET @missing += N' [MES.FVN_SchemaMigration]';
ELSE
BEGIN
    /* 014 = FVN_PCTPSite / FVN_Warehouse / FVN_Rack / FVN_Slot, 015 = FVN_STOCKTP / FVN_SlotLot / vFVN_STOCKTP */
    IF OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL   SET @missing += N' [dbo.FVN_PCTPSite (014)]';
    IF OBJECT_ID(N'dbo.FVN_Warehouse', N'U') IS NULL  SET @missing += N' [dbo.FVN_Warehouse (014)]';
    IF OBJECT_ID(N'dbo.FVN_Rack', N'U') IS NULL       SET @missing += N' [dbo.FVN_Rack (014)]';
    IF OBJECT_ID(N'dbo.FVN_Slot', N'U') IS NULL       SET @missing += N' [dbo.FVN_Slot (014)]';
    IF OBJECT_ID(N'dbo.FVN_SlotLot', N'U') IS NULL    SET @missing += N' [dbo.FVN_SlotLot (015)]';
    IF OBJECT_ID(N'dbo.vFVN_STOCKTP', N'V') IS NULL   SET @missing += N' [dbo.vFVN_STOCKTP (015)]';
END
IF @missing <> N''
BEGIN
    DECLARE @msg nvarchar(2000) = N'Migration 093 prerequisites missing:' + @missing + N'. Nothing was changed. Run 05_MES/Diagnostics/094_PrerequisiteCheck.sql, apply the missing migrations in order, then re-run 093.';
    RAISERROR(@msg, 16, 1);
    SET NOEXEC ON;
END
GO

IF OBJECT_ID(N'dbo.usp_FVN_Report_CurrentStock', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_Report_CurrentStock;   -- re-runnable without CREATE OR ALTER (re-grant EXECUTE if you had granted it)
GO
CREATE PROCEDURE dbo.usp_FVN_Report_CurrentStock
    @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;

    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    IF @SiteCode IS NULL OR @SiteCode = N''
        THROW 51401, N'usp_FVN_Report_CurrentStock: @SiteCode is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 51402, N'usp_FVN_Report_CurrentStock: SiteCode is not an active PCTP site.', 1;

    /*
      LOT identity (same rule as delivery confirmation): a full LOT (> 13 chars) matches exactly; a 13-character root is
      accepted only when it maps to exactly one physical LOT OF THIS SITE. Several slot allocations of the same physical LOT stay
      separate location rows.
      Every LOT with SLCONLAI > 0 is reported: its rows add up to SLCONLAI. Quantity not covered by an active SlotLot row
      (imported stock / partial put-away) is one extra row with LocationCode = N'Chua gan slot'.
      QrData = full QR of the SlotLot row (falls back to TemCode).
    */
    ;WITH SiteStock AS
    (
        SELECT stp.*
        FROM dbo.vFVN_STOCKTP AS stp
        WHERE stp.SiteCode = @SiteCode
    ),
    StockLotKeys AS
    (
        SELECT
            LEFT(RTRIM(LOT), 13) AS LotKey,
            COUNT(DISTINCT RTRIM(LOT)) AS PhysicalLotCount
        FROM SiteStock
        GROUP BY LEFT(RTRIM(LOT), 13)
    ),
    Slotted AS
    (
        SELECT
            stp.LOT AS StockLot,
            sl.ItemCode AS SlotItemCode,
            sl.Quantity AS SlotQuantity,
            sl.ImportDate AS SlotImportDate,
            sl.MaPhieu AS SlotMaPhieu,
            ISNULL(NULLIF(sl.QrData, N''), sl.TemCode) AS SlotQr,
            CASE WHEN s.SlotId IS NOT NULL
                 THEN w.Name + N'-' + r.RackName + N'-Slot' + CAST(s.SlotNumber AS nvarchar(20))
                 ELSE NULL END AS SlotLocation,
            r.RackName AS RackName,
            s.SlotNumber AS SlotNumber,
            w.Name AS WarehouseName
        FROM SiteStock AS stp
        LEFT JOIN StockLotKeys AS lk
            ON lk.LotKey = LEFT(RTRIM(stp.LOT), 13)
        INNER JOIN dbo.FVN_SlotLot AS sl
            ON sl.SiteCode = @SiteCode
           AND sl.PhieuStatus = 0
           AND
           (
                (LEN(RTRIM(stp.LOT)) > 13 AND RTRIM(sl.LotNo) = RTRIM(stp.LOT))
                OR
                (LEN(RTRIM(stp.LOT)) <= 13
                 AND lk.PhysicalLotCount = 1
                 AND LEFT(RTRIM(sl.LotNo), 13) = LEFT(RTRIM(stp.LOT), 13))
           )
        LEFT JOIN dbo.FVN_Slot AS s
            ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
        LEFT JOIN dbo.FVN_Rack AS r
            ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
        LEFT JOIN dbo.FVN_Warehouse AS w
            ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE ISNULL(stp.SLCONLAI, 0) > 0
    ),
    SlottedTotal AS
    (
        SELECT StockLot, SUM(SlotQuantity) AS SlotQty
        FROM Slotted
        GROUP BY StockLot
    )
    SELECT
        u.ItemCode,
        u.LotNo,
        u.QrData,
        u.Quantity,
        u.LocationCode,
        u.Status,
        u.ItemName,
        u.Model,
        u.NgaySX,
        u.CaSX,
        u.SlSanXuat,
        u.SlDaNhap,
        u.SlDaXuat,
        u.SlTonLot,
        u.NgayNhap,
        u.NgayXuat,
        u.SlotImportDate,
        u.SlotMaPhieu
    FROM
    (
        SELECT
            ISNULL(sd.SlotItemCode, stp.PART) AS ItemCode,
            stp.LOT AS LotNo,
            sd.SlotQr AS QrData,
            sd.SlotQuantity AS Quantity,
            sd.SlotLocation AS LocationCode,
            CASE WHEN stp.SATUS = 1 THEN N'Da ket thuc' ELSE N'Dang mo' END AS Status,
            stp.NAME AS ItemName,
            stp.MODEL AS Model,
            stp.NGAYSX AS NgaySX,
            stp.CASX AS CaSX,
            stp.SLSX AS SlSanXuat,
            stp.SLNHAP AS SlDaNhap,
            stp.SLXUAT AS SlDaXuat,
            stp.SLCONLAI AS SlTonLot,
            stp.NGAYNHAP AS NgayNhap,
            stp.NGAYXUAT AS NgayXuat,
            sd.SlotImportDate AS SlotImportDate,
            sd.SlotMaPhieu AS SlotMaPhieu,
            sd.WarehouseName AS SortWarehouse,
            sd.RackName AS SortRack,
            sd.SlotNumber AS SortSlot
        FROM SiteStock AS stp
        INNER JOIN Slotted AS sd ON sd.StockLot = stp.LOT
        WHERE ISNULL(stp.SLCONLAI, 0) > 0

        UNION ALL

        SELECT
            stp.PART AS ItemCode,
            stp.LOT AS LotNo,
            CAST(NULL AS nvarchar(max)) AS QrData,
            stp.SLCONLAI - ISNULL(st.SlotQty, 0) AS Quantity,
            N'Chua gan slot' AS LocationCode,
            CASE WHEN stp.SATUS = 1 THEN N'Da ket thuc' ELSE N'Dang mo' END AS Status,
            stp.NAME AS ItemName,
            stp.MODEL AS Model,
            stp.NGAYSX AS NgaySX,
            stp.CASX AS CaSX,
            stp.SLSX AS SlSanXuat,
            stp.SLNHAP AS SlDaNhap,
            stp.SLXUAT AS SlDaXuat,
            stp.SLCONLAI AS SlTonLot,
            stp.NGAYNHAP AS NgayNhap,
            stp.NGAYXUAT AS NgayXuat,
            CAST(NULL AS datetime) AS SlotImportDate,
            CAST(NULL AS nvarchar(100)) AS SlotMaPhieu,
            N'~' AS SortWarehouse,
            N'~' AS SortRack,
            2147483647 AS SortSlot
        FROM SiteStock AS stp
        LEFT JOIN SlottedTotal AS st ON st.StockLot = stp.LOT
        WHERE ISNULL(stp.SLCONLAI, 0) > 0
          AND stp.SLCONLAI - ISNULL(st.SlotQty, 0) > 0
    ) AS u
    -- newest receipt first (NULL last); same day: group by LOT, then location.
    ORDER BY (SELECT MAX(d.v) FROM (VALUES (u.NgayNhap), (u.SlotImportDate)) AS d(v)) DESC,
             u.LotNo, u.SortWarehouse, u.SortRack, u.SortSlot;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '093')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('093', N'usp_FVN_Report_CurrentStock per Site');
GO
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '093';
GO
SET NOEXEC OFF;
GO
