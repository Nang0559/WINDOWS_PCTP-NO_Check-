/*
 Migration 249: Vung (PART / WIP / FG) la thuoc tinh cua KHO; Rack va Slot ke thua. Moi Kho that co rack ao A0.

 Why (screen "Map Slot kho MES - Vung PART / WIP"):
   * dbo.FVN_Warehouse.AreaCode is the area of a Kho (127), but MES.usp_FVN_Warehouse_SetAreaCode (127, called by the Map Center) only wrote that
     one column. The per-Slot rows dbo.FVN_InventoryAreaSlot, which every stock consumer reads, were never created for the Slots of the Kho, so a
     Kho of area FG showed one line per Slot with "Chua gan vung (Kho thuoc vung FG)" and the user had to assign Slot by Slot.
   * New Racks / Slots created later never got an area row or the Location of their Kho either.
   * The virtual A0 existed only as one system Kho per area (KHO_AO_*); a real Kho (40/50/60/70) had no A0 rack of its own.

 What:
   - MES.usp_FVN_Warehouse_SetAreaCode: after setting Kho.AreaCode it cascades the area to every Slot of the Kho (MES.usp_FVN_Warehouse_SetArea, 096,
     which still refuses to relabel a Kho whose Location holds stock) and ensures the A0 rack.
   - MES.usp_FVN_Warehouse_EnsureA0Rack(@SiteCode, @WarehouseId = NULL, @ActorCode): rack 'A0' with Slot 1 for real Kho (not KHO_AO_*). Idempotent.
   - dbo.TR_FVN_Slot_InheritWarehouseAreaLocation: a new active Slot receives the area (FVN_InventoryAreaSlot) and the Location (FVN_SlotMesLocation,
     same projection as 086) of its Kho, when the Kho has them. Never overwrites an existing row.
   - MES.vw_FVN_WarehouseRackAreaStatus: one row per Kho / Rack (Slots only counted) with RackStatus - the source of the new Kho / Rack screen.
   - Backfill: every active Kho that already has an AreaCode gets its Slots' area, Location projection and A0 rack. A Kho that cannot be relabelled
     (stock) is reported by a warning and left unchanged; nothing is deleted.
 Not changed: the system A0 Kho per area (KHO_AO_PART / KHO_AO_WIP / KHO_AO_NHAP_LOAT) and the code that posts into them.
 SQL Server 2016 compatible. Apply after 248. Re-runnable. Rollback: Rollback/249_ROLLBACK.sql
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59750, 'Migration 249 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '248')
    THROW 59751, 'Migration 248 must be registered before 249.', 1;
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_SetArea', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Warehouse_SetAreaCode', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Warehouse_SyncSlotLocations', N'P') IS NULL
   OR COL_LENGTH(N'dbo.FVN_Warehouse', N'AreaCode') IS NULL
    THROW 59752, 'Migrations 086 / 096 / 127 (Kho area and Location) are missing.', 1;
GO

SET QUOTED_IDENTIFIER ON;
GO

/* ---------------------------------------------------------------- 1. rack ao A0 of a real Kho */
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_EnsureA0Rack', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Warehouse_EnsureA0Rack AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Warehouse_EnsureA0Rack
    @SiteCode    nvarchar(30),
    @WarehouseId int = NULL,            /* NULL = every active real Kho of the Site */
    @ActorCode   nvarchar(100) = N'SYSTEM:A0RACK'
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 59753, N'SiteCode là bắt buộc.', 1;

    DECLARE @Created TABLE (WarehouseId int PRIMARY KEY);
    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT dbo.FVN_Rack (SiteCode, WarehouseId, RackName, RackRowCount, ColumnCount, IsActive)
        OUTPUT inserted.WarehouseId INTO @Created (WarehouseId)
        SELECT w.SiteCode, w.WarehouseId, N'A0', 1, 1, 1
        FROM dbo.FVN_Warehouse AS w
        WHERE w.SiteCode = @SiteCode AND w.IsActive = 1
          AND w.Name NOT IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT')
          AND (@WarehouseId IS NULL OR w.WarehouseId = @WarehouseId)
          AND NOT EXISTS (SELECT 1 FROM dbo.FVN_Rack AS r WHERE r.SiteCode = w.SiteCode AND r.WarehouseId = w.WarehouseId AND r.RackName = N'A0');

        /* a rack named A0 that was switched off is switched on again; its Slot 1 is created if missing */
        UPDATE r SET IsActive = 1
        FROM dbo.FVN_Rack AS r
        JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE r.SiteCode = @SiteCode AND r.RackName = N'A0' AND r.IsActive = 0 AND w.IsActive = 1
          AND w.Name NOT IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT')
          AND (@WarehouseId IS NULL OR w.WarehouseId = @WarehouseId);

        /* The Slot trigger gives the new Slot the area and the Location of its Kho. */
        INSERT dbo.FVN_Slot (SiteCode, RackId, SlotNumber, IsOccupied, Capacity, IsActive)
        SELECT r.SiteCode, r.RackId, 1, 0, 999999999, 1
        FROM dbo.FVN_Rack AS r
        JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE r.SiteCode = @SiteCode AND r.RackName = N'A0' AND r.IsActive = 1 AND w.IsActive = 1
          AND w.Name NOT IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT')
          AND (@WarehouseId IS NULL OR w.WarehouseId = @WarehouseId)
          AND NOT EXISTS (SELECT 1 FROM dbo.FVN_Slot AS s WHERE s.SiteCode = r.SiteCode AND s.RackId = r.RackId AND s.SlotNumber = 1);

        COMMIT TRANSACTION;
        SELECT COUNT(*) AS A0RacksCreated FROM @Created;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------- 2. a new Slot inherits area + Location of its Kho */
IF OBJECT_ID(N'dbo.TR_FVN_Slot_InheritWarehouseAreaLocation', N'TR') IS NOT NULL
    DROP TRIGGER dbo.TR_FVN_Slot_InheritWarehouseAreaLocation;
GO
CREATE TRIGGER dbo.TR_FVN_Slot_InheritWarehouseAreaLocation
ON dbo.FVN_Slot
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    INSERT dbo.FVN_InventoryAreaSlot (SiteCode, SlotId, AreaCode, IsActive, CreatedBy)
    SELECT i.SiteCode, i.SlotId, w.AreaCode, 1, N'TRIGGER:SLOT_INHERIT'
    FROM inserted AS i
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = i.SiteCode AND r.RackId = i.RackId
    JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
    WHERE i.IsActive = 1 AND w.AreaCode IN ('PART', 'WIP', 'FG')
      AND NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot AS x WHERE x.SiteCode = i.SiteCode AND x.SlotId = i.SlotId);

    INSERT dbo.FVN_SlotMesLocation (SiteCode, SlotId, LocationNo, IsPrimary, IsActive, CreatedBy)
    SELECT i.SiteCode, i.SlotId, w.IfsLocationNo, 1, 1, N'TRIGGER:SLOT_INHERIT'
    FROM inserted AS i
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = i.SiteCode AND r.RackId = i.RackId
    JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
    WHERE i.IsActive = 1 AND w.IfsLocationNo IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.FVN_SlotMesLocation AS x WHERE x.SiteCode = i.SiteCode AND x.SlotId = i.SlotId AND x.LocationNo = w.IfsLocationNo);
END;
GO

/* ---------------------------------------------------------------- 3. SetAreaCode cascades to the Slots */
ALTER PROCEDURE MES.usp_FVN_Warehouse_SetAreaCode @SiteCode nvarchar(30), @WarehouseId int, @AreaCode varchar(8), @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N'')))); SET @AreaCode = UPPER(LTRIM(RTRIM(ISNULL(@AreaCode, ''))));
    IF @SiteCode = N'' OR @WarehouseId <= 0 THROW 57933, N'SiteCode / WarehouseId bắt buộc.', 1;
    IF @AreaCode NOT IN ('PART', 'WIP', 'FG') THROW 57934, N'AreaCode phải là PART, WIP hoặc FG.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_Area WHERE SiteCode = @SiteCode AND AreaCode = @AreaCode AND IsActive = 1) THROW 57935, N'Area không tồn tại tại Site.', 1;
    IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND Name IN (N'KHO_AO_NHAP_LOAT', N'KHO_AO_PART', N'KHO_AO_WIP')) THROW 57937, N'Không đổi Area của A0 hệ thống.', 1;
    IF NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode, N''))), N'') IS NULL THROW 57936, N'ActorCode là bắt buộc.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.FVN_Warehouse SET AreaCode = @AreaCode, ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = @ActorCode
         WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND IsActive = 1;
        IF @@ROWCOUNT = 0 THROW 57936, N'Warehouse không tồn tại / inactive.', 1;

        /* Vung la cua Kho: moi Slot cua Kho theo vung nay (096; refused while the Kho Location holds stock and the area changes). */
        EXEC MES.usp_FVN_Warehouse_SetArea @SiteCode = @SiteCode, @WarehouseId = @WarehouseId, @AreaCode = @AreaCode, @ActorCode = @ActorCode;
        EXEC MES.usp_FVN_Warehouse_EnsureA0Rack @SiteCode = @SiteCode, @WarehouseId = @WarehouseId, @ActorCode = @ActorCode;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------- 4. Kho / Rack status for the screen */
IF OBJECT_ID(N'MES.vw_FVN_WarehouseRackAreaStatus', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_WarehouseRackAreaStatus AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_WarehouseRackAreaStatus
AS
SELECT w.SiteCode, w.WarehouseId, w.Name AS WarehouseName, w.AreaCode AS WarehouseAreaCode,
       w.IfsWarehouseCode, w.IfsLocationNo AS WarehouseLocationNo,
       r.RackId, r.RackName,
       CAST(CASE WHEN r.RackName IN (N'A0', N'RACK_AO') THEN 1 ELSE 0 END AS bit) AS IsA0Rack,
       CAST(CASE WHEN w.Name IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT') THEN 1 ELSE 0 END AS bit) AS IsSystemA0Warehouse,
       CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.FVN_Rack AS a0 WHERE a0.SiteCode = w.SiteCode AND a0.WarehouseId = w.WarehouseId
                              AND a0.IsActive = 1 AND a0.RackName IN (N'A0', N'RACK_AO')) THEN 1 ELSE 0 END AS bit) AS WarehouseHasA0Rack,
       ISNULL(x.SlotCount, 0) AS SlotCount,
       ISNULL(x.SlotWithAreaCount, 0) AS SlotWithAreaCount,
       ISNULL(x.SlotReadyCount, 0) AS SlotReadyCount,
       CASE WHEN w.AreaCode IS NULL THEN 'WAREHOUSE_NO_AREA'
            WHEN r.RackId IS NULL THEN 'NO_RACK'
            WHEN ISNULL(x.SlotWithAreaCount, 0) < ISNULL(x.SlotCount, 0) THEN 'SLOT_AREA_MISSING'
            WHEN w.IfsWarehouseCode IS NULL THEN 'NO_IFS_MAP'
            WHEN w.IfsLocationNo IS NULL THEN 'NO_WH_LOCATION'
            WHEN ISNULL(x.SlotReadyCount, 0) < ISNULL(x.SlotCount, 0) THEN 'LOCATION_NOT_SYNCED'
            ELSE 'READY' END AS RackStatus
FROM dbo.FVN_Warehouse AS w
LEFT JOIN dbo.FVN_Rack AS r ON r.SiteCode = w.SiteCode AND r.WarehouseId = w.WarehouseId AND r.IsActive = 1
OUTER APPLY
(
    SELECT COUNT(*) AS SlotCount,
           ISNULL(SUM(t.HasArea), 0) AS SlotWithAreaCount,
           ISNULL(SUM(t.IsReady), 0) AS SlotReadyCount
    FROM
    (
        /* the Kho comparison (outer reference) is evaluated per Slot here, so no aggregate mixes outer and inner columns */
        SELECT CASE WHEN a.SlotId IS NOT NULL THEN 1 ELSE 0 END AS HasArea,
               CASE WHEN a.SlotId IS NOT NULL AND sm.LocationNo IS NOT NULL AND loc.IsActive = 1
                         AND loc.WarehouseCode = w.IfsWarehouseCode THEN 1 ELSE 0 END AS IsReady
        FROM dbo.FVN_Slot AS s
        LEFT JOIN dbo.FVN_InventoryAreaSlot AS a ON a.SiteCode = s.SiteCode AND a.SlotId = s.SlotId AND a.IsActive = 1
        LEFT JOIN dbo.FVN_SlotMesLocation AS sm ON sm.SiteCode = s.SiteCode AND sm.SlotId = s.SlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1
        LEFT JOIN MES.FVN_IfsInventoryLocation AS loc ON loc.SiteCode = sm.SiteCode AND loc.LocationNo = sm.LocationNo
        WHERE s.SiteCode = r.SiteCode AND s.RackId = r.RackId AND s.IsActive = 1
    ) AS t
) AS x
WHERE w.IsActive = 1;
GO

/* ---------------------------------------------------------------- 5. backfill: Kho that already has an area */
DECLARE @Site nvarchar(30), @WhId int, @Area varchar(8), @Loc nvarchar(100), @Name nvarchar(200);
DECLARE @Skipped TABLE (SiteCode nvarchar(30), WarehouseName nvarchar(200), Reason nvarchar(2000));
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT SiteCode, WarehouseId, AreaCode, IfsLocationNo, Name
    FROM dbo.FVN_Warehouse
    WHERE IsActive = 1 AND AreaCode IN ('PART', 'WIP', 'FG')
      AND Name NOT IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT');
OPEN c; FETCH NEXT FROM c INTO @Site, @WhId, @Area, @Loc, @Name;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        EXEC MES.usp_FVN_Warehouse_SetArea @SiteCode = @Site, @WarehouseId = @WhId, @AreaCode = @Area, @ActorCode = N'MIGRATION:249';
        EXEC MES.usp_FVN_Warehouse_EnsureA0Rack @SiteCode = @Site, @WarehouseId = @WhId, @ActorCode = N'MIGRATION:249';
        IF @Loc IS NOT NULL
            EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode = @Site, @WarehouseId = @WhId, @ActorCode = N'MIGRATION:249';
    END TRY
    BEGIN CATCH
        INSERT @Skipped VALUES (@Site, @Name, ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM c INTO @Site, @WhId, @Area, @Loc, @Name;
END;
CLOSE c; DEALLOCATE c;

IF EXISTS (SELECT 1 FROM @Skipped)
BEGIN
    RAISERROR(N'Migration 249: có Kho chưa cascade được vùng xuống Slot (xem danh sách dưới); các Kho khác đã xong.', 10, 1) WITH NOWAIT;
    SELECT SiteCode, WarehouseName, Reason FROM @Skipped;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '249')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('249', N'Kho area cascades to Racks/Slots; A0 rack per real Kho; Slot inherits area + Location; vw_FVN_WarehouseRackAreaStatus');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '249';

-- Diagnostic: Kho / Rack still not READY.
SELECT SiteCode, WarehouseName, WarehouseAreaCode, RackName, SlotCount, SlotWithAreaCount, SlotReadyCount, RackStatus
FROM MES.vw_FVN_WarehouseRackAreaStatus
WHERE RackStatus <> 'READY'
ORDER BY SiteCode, WarehouseName, RackName;
GO
