/*
 Migration 230A: repair dbo.usp_FVN_Report_CurrentStock after MES FG LOT cutover.
 The legacy dbo.vFVN_STOCKTP was intentionally retired by migration 210.
 Source of FG LOT balances is MES.vw_FVN_FgLotRegister; this procedure is Site-scoped.
 Keeps the existing result-set contract consumed by CurrentStockRepository.
 Re-runnable. Uses ALTER (not DROP) to preserve existing EXECUTE permissions.
 Apply only in FVN_PCTP after 209B and 210.
*/
SET NOCOUNT ON;
GO

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59820, N'Migration 230A may run only in FVN_PCTP.', 1;

IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59821, N'MES.FVN_SchemaMigration is missing.', 1;

IF OBJECT_ID(N'MES.vw_FVN_FgLotRegister', N'V') IS NULL
    THROW 59822, N'MES.vw_FVN_FgLotRegister is required. Do not recreate the retired dbo.vFVN_STOCKTP.', 1;

IF OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotLot', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Slot', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Rack', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Warehouse', N'U') IS NULL
    THROW 59823, N'Migration 230A prerequisites (Site / SlotLot / Slot / Rack / Warehouse) are missing.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209B')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210')
    THROW 59824, N'Migrations 209B and 210 must be recorded before migration 230A.', 1;

IF COL_LENGTH(N'MES.vw_FVN_FgLotRegister', N'SiteCode') IS NULL
   OR COL_LENGTH(N'MES.vw_FVN_FgLotRegister', N'LOT') IS NULL
   OR COL_LENGTH(N'MES.vw_FVN_FgLotRegister', N'PART') IS NULL
   OR COL_LENGTH(N'MES.vw_FVN_FgLotRegister', N'SLCONLAI') IS NULL
    THROW 59825, N'MES.vw_FVN_FgLotRegister is missing required columns.', 1;
GO

/* CREATE stub only when absent; ALTER below preserves permissions on an existing procedure. */
IF OBJECT_ID(N'dbo.usp_FVN_Report_CurrentStock', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Report_CurrentStock AS RETURN 0;');
GO

ALTER PROCEDURE dbo.usp_FVN_Report_CurrentStock
    @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;

    SET @SiteCode = LTRIM(RTRIM(@SiteCode));
    IF @SiteCode IS NULL OR @SiteCode = N''
        THROW 59826, N'usp_FVN_Report_CurrentStock: @SiteCode is required.', 1;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.FVN_PCTPSite
        WHERE SiteCode = @SiteCode AND IsActive = 1
    )
        THROW 59827, N'usp_FVN_Report_CurrentStock: SiteCode is not an active PCTP site.', 1;

    /*
      MES.vw_FVN_FgLotRegister is the canonical FG LOT source after migration 209B.
      A full LOT (>13 chars) matches exactly. A 13-char root is accepted only when
      it identifies one physical LOT within the requested Site.
      Allocated quantities remain separate by location. Any positive balance not
      covered by active SlotLot allocations is returned as "Chua gan slot".
    */
    ;WITH SiteStock AS
    (
        SELECT stp.*
        FROM MES.vw_FVN_FgLotRegister AS stp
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
    ORDER BY
        (SELECT MAX(d.v) FROM (VALUES (u.NgayNhap), (u.SlotImportDate)) AS d(v)) DESC,
        u.LotNo, u.SortWarehouse, u.SortRack, u.SortSlot;
END;
GO

/* Verify the deployed signature and record the repair only after ALTER succeeded. */
IF NOT EXISTS
(
    SELECT 1
    FROM sys.parameters
    WHERE object_id = OBJECT_ID(N'dbo.usp_FVN_Report_CurrentStock')
      AND name = N'@SiteCode'
      AND TYPE_NAME(user_type_id) = N'nvarchar'
      AND max_length = 60
)
    THROW 59828, N'Migration 230A verification failed: @SiteCode nvarchar(30) was not deployed.', 1;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '230A')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('230A', N'Repair current stock report for canonical MES FG LOT register and Site scope');
GO

SELECT
    p.name AS ParameterName,
    TYPE_NAME(p.user_type_id) AS DataType,
    p.max_length
FROM sys.parameters AS p
WHERE p.object_id = OBJECT_ID(N'dbo.usp_FVN_Report_CurrentStock');
GO
