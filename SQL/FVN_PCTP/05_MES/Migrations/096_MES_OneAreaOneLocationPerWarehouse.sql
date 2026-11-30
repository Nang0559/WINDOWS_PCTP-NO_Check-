/*
 Migration 096: ONE AREA + ONE IFS LOCATION PER KHO (warehouse) so MES stock is never multiplied by the number of Slots.

 Why (found by reading the SQL at commit 3d9c71f, confirmed with the 086 check script on the target DB = no shared Location yet):
   MES.FVN_InventoryBalance has a Location dimension but NO Slot dimension. Since 086 every Slot of a Kho carries the SAME Location, and several
   objects joined  Balance -> dbo.FVN_SlotMesLocation -> dbo.FVN_InventoryAreaSlot  (one row per Slot):
     * 033 usp_FVN_GenerateComponentDemand (and the 034 V2 variant)  : SUM(OnHand - Reserved) multiplied by the Slot count -> shortage reported as enough.
     * 082 usp_FVN_ComponentFlow_Grid / _Summary                      : PART / WIP stock multiplied.
     * 021 dbo.vFVN_PCTP_SlotInventory (used by 088 FG flow)          : every stock row repeated on every Slot of the Kho.
     * 019 usp_FVN_Slot_SaveLots compared ONE Slot with the WHOLE Location, so saving any Slot of a multi-Slot Kho failed (51917).
   Decision (option A): a Kho has exactly one area (PART / WIP / FG) and exactly one IFS Location, and a Location belongs to exactly one Kho.
   Therefore  Location = Kho = area  and stock by (LOT, Location) is stock by (LOT, area): the PART and the WIP quantity of one LOT sit in
   different Locations (e.g. 20_PART and 30_WIP) because they are different Kho. Stock per Slot stays NOT derivable from the balance
   (FVN_SlotLot remains the Slot placement projection); that is a consequence of option A, not something this migration can change.

 Adds / changes (nothing is deleted; no stock, Rack, Slot or Location row is modified):
   - UX_FVN_Warehouse_IfsLocation : a Location can be used by one active Kho of a Site only (pre-flight stops if the data already violates it).
   - MES.vw_FVN_LocationArea      : ONE row per (Site, Location) with its area; AreaCount = 1 means unambiguous. Every stock join uses this view.
   - MES.vw_FVN_WarehouseAreaStatus : per Kho  OK / NO_LOCATION / LOCATION_SHARED / NO_AREA / MULTI_AREA / AREA_INCOMPLETE.
   - MES.usp_FVN_Warehouse_SetArea (new): sets the area of every Slot of a Kho in one step (refused while the Kho Location holds stock and the area would change).
   - MES.usp_FVN_Warehouse_SetLocation (ALTER): refuses a Location already used by another Kho (57892).
   - MES.usp_FVN_SlotMesLocation_Assign (ALTER): refuses an area different from the other Slots of the same Kho (57897).
   - dbo.TR_FVN_Slot_InheritWarehouseLocation (ALTER): a new Slot also inherits the single area of its Kho.
   - ALTER of the consumers above (019 / 033 / 034 V2 if live / 082 / 021 / 088 grid) to join the single-row resolver instead of the Slot rows.
     082 note: the WIP quantity now counts StockState 'WIP' (what 033 / 034 post when they move PART -> WIP) besides 'AVAILABLE'.
   - MES.vw_FVN_LotLocationStock : stock per LOT x Location (state, Kho, area).   MES.vw_FVN_LotAreaStock : per LOT, quantity in PART / WIP / FG.
 Apply after 095 (sqlcmd -b -I). Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57890, 'Migration 096 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '086')
    THROW 57891, 'Migration 086 must be registered before 096.', 1;
IF COL_LENGTH(N'dbo.FVN_Warehouse', N'IfsLocationNo') IS NULL
   OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot', N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_SlotLot', N'U') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_Slot_SaveLots', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Grid', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentFlow_Summary', N'P') IS NULL
   OR OBJECT_ID(N'dbo.vFVN_PCTP_SlotInventory', N'V') IS NULL OR OBJECT_ID(N'MES.usp_FVN_FgFlow_Grid', N'P') IS NULL
    THROW 57893, 'Objects of migrations 019 / 021 / 033 / 082 / 086 / 088 are missing.', 1;

/* pre-flight: a Location used by two active Kho of one Site (nothing is changed when this fires) */
IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE IsActive = 1 AND IfsLocationNo IS NOT NULL GROUP BY SiteCode, IfsLocationNo HAVING COUNT(*) > 1)
BEGIN
    SELECT SiteCode, IfsLocationNo, COUNT(*) AS Warehouses
    FROM dbo.FVN_Warehouse WHERE IsActive = 1 AND IfsLocationNo IS NOT NULL
    GROUP BY SiteCode, IfsLocationNo HAVING COUNT(*) > 1;
    THROW 57894, 'A Location is used by more than one active Kho (see the result set). Give each Kho its own Location (MES.usp_FVN_Warehouse_SetLocation), then run 096 again.', 1;
END;
GO

/* ------------------------------------------------------------------ 1. a Location belongs to one Kho */
SET QUOTED_IDENTIFIER ON;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_FVN_Warehouse_IfsLocation' AND object_id = OBJECT_ID(N'dbo.FVN_Warehouse'))
    CREATE UNIQUE INDEX UX_FVN_Warehouse_IfsLocation ON dbo.FVN_Warehouse (SiteCode, IfsLocationNo)
    WHERE IsActive = 1 AND IfsLocationNo IS NOT NULL;
GO

/* ------------------------------------------------------------------ 2. resolver: ONE row per (Site, Location) */
IF OBJECT_ID(N'MES.vw_FVN_LocationArea', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_LocationArea AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_LocationArea
AS
/* Same source rows the old joins used (primary active Slot -> Location, active area of the Slot), collapsed to one row per Location.
   AreaCount > 1 = the Location is used by Slots of different areas (not allowed from 096 on); consumers ignore such a Location instead of counting it twice. */
SELECT sm.SiteCode, sm.LocationNo,
       MIN(ar.AreaCode)                                  AS AreaCode,
       COUNT(DISTINCT ar.AreaCode)                       AS AreaCount,
       MIN(r.WarehouseId)                                AS WarehouseId,
       COUNT(DISTINCT r.WarehouseId)                     AS WarehouseCount,
       COUNT(DISTINCT sm.SlotId)                         AS SlotCount,
       MIN(CASE WHEN s.IsActive = 1 THEN sm.SlotId END)  AS RepresentativeSlotId
FROM dbo.FVN_SlotMesLocation AS sm
JOIN dbo.FVN_InventoryAreaSlot AS ar ON ar.SiteCode = sm.SiteCode AND ar.SlotId = sm.SlotId AND ar.IsActive = 1
LEFT JOIN dbo.FVN_Slot AS s ON s.SiteCode = sm.SiteCode AND s.SlotId = sm.SlotId
LEFT JOIN dbo.FVN_Rack AS r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
WHERE sm.IsPrimary = 1 AND sm.IsActive = 1
GROUP BY sm.SiteCode, sm.LocationNo;
GO

/* ------------------------------------------------------------------ 3. Kho status */
IF OBJECT_ID(N'MES.vw_FVN_WarehouseAreaStatus', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_WarehouseAreaStatus AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_WarehouseAreaStatus
AS
SELECT w.SiteCode, w.WarehouseId, w.Name AS WarehouseName, w.IfsWarehouseCode, w.IfsLocationNo,
       x.SlotCount, x.SlotsWithArea, x.AreaCount, x.AreaCode,
       CASE WHEN w.IfsLocationNo IS NULL THEN 'NO_LOCATION'
            WHEN EXISTS (SELECT 1 FROM dbo.FVN_Warehouse AS o
                         WHERE o.SiteCode = w.SiteCode AND o.IfsLocationNo = w.IfsLocationNo AND o.IsActive = 1 AND o.WarehouseId <> w.WarehouseId)
                 THEN 'LOCATION_SHARED'
            WHEN x.AreaCount = 0 THEN 'NO_AREA'
            WHEN x.AreaCount > 1 THEN 'MULTI_AREA'
            WHEN x.SlotsWithArea < x.SlotCount THEN 'AREA_INCOMPLETE'
            ELSE 'OK' END AS AreaStatus
FROM dbo.FVN_Warehouse AS w
OUTER APPLY
(
    SELECT COUNT(s.SlotId) AS SlotCount,
           SUM(CASE WHEN a.SlotId IS NOT NULL THEN 1 ELSE 0 END) AS SlotsWithArea,
           COUNT(DISTINCT a.AreaCode) AS AreaCount,
           MIN(a.AreaCode) AS AreaCode
    FROM dbo.FVN_Rack AS r
    JOIN dbo.FVN_Slot AS s ON s.SiteCode = r.SiteCode AND s.RackId = r.RackId AND s.IsActive = 1
    LEFT JOIN dbo.FVN_InventoryAreaSlot AS a ON a.SiteCode = s.SiteCode AND a.SlotId = s.SlotId AND a.IsActive = 1
    WHERE r.SiteCode = w.SiteCode AND r.WarehouseId = w.WarehouseId AND r.IsActive = 1
) AS x
WHERE w.IsActive = 1;
GO

/* ------------------------------------------------------------------ 4. SetLocation: one Kho per Location */
ALTER PROCEDURE MES.usp_FVN_Warehouse_SetLocation
    @SiteCode    nvarchar(30),
    @WarehouseId int,
    @LocationNo  nvarchar(100) = NULL,   /* NULL = remove the Location of the Kho (its Slots stop being READY) */
    @ActorCode   nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @LocationNo = NULLIF(LTRIM(RTRIM(ISNULL(@LocationNo, N''))), N'');
    IF @SiteCode = N'' OR @WarehouseId IS NULL THROW 57873, N'SiteCode và WarehouseId là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 57874, N'ActorCode là bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 57875, N'Site chưa được khai báo (dbo.FVN_PCTPSite) hoặc đang ngừng dùng.', 1;

    DECLARE @IfsWh nvarchar(60);
    SELECT @IfsWh = IfsWarehouseCode FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND IsActive = 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND IsActive = 1)
        THROW 57876, N'Kho không tồn tại hoặc đang ngừng dùng trong Site.', 1;
    IF @LocationNo IS NOT NULL
    BEGIN
        IF @IfsWh IS NULL
            THROW 57878, N'Kho chưa map Kho IFS. Map Kho PCTP ↔ Kho IFS trước, rồi chọn Location của kho IFS đó.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND IsActive = 1)
            THROW 57879, N'Location chưa có hoặc đã ngừng trong IFS của Site. Đồng bộ INVENTORY_LOCATION từ IFS rồi chọn lại.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND WarehouseCode = @IfsWh)
            THROW 57880, N'Location thuộc kho IFS khác với Kho IFS đã map cho Kho này.', 1;
        IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND IfsLocationNo = @LocationNo AND IsActive = 1 AND WarehouseId <> @WarehouseId)
            THROW 57892, N'Location này đã được Kho PCTP khác của Site dùng. Mỗi Kho một Location riêng (PART / WIP / FG tách theo Location) để tồn không bị nhân.', 1;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE dbo.FVN_Warehouse
           SET IfsLocationNo = @LocationNo, ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = @ActorCode
         WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId;
        EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode = @SiteCode, @WarehouseId = @WarehouseId, @ActorCode = @ActorCode;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ------------------------------------------------------------------ 5. SetArea: one area for the whole Kho */
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_SetArea', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Warehouse_SetArea AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Warehouse_SetArea
    @SiteCode    nvarchar(30),
    @WarehouseId int,
    @AreaCode    varchar(8) = NULL,      /* PART / WIP / FG; NULL = remove the area of every Slot of the Kho */
    @ActorCode   nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @AreaCode = NULLIF(UPPER(LTRIM(RTRIM(ISNULL(@AreaCode, '')))), '');
    IF @SiteCode = N'' OR @WarehouseId IS NULL THROW 57895, N'SiteCode và WarehouseId là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 57895, N'ActorCode là bắt buộc.', 1;
    IF @AreaCode IS NOT NULL AND @AreaCode NOT IN ('PART', 'WIP', 'FG') THROW 57895, N'Vùng kho phải là PART, WIP hoặc FG.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 57895, N'Site chưa được khai báo (dbo.FVN_PCTPSite) hoặc đang ngừng dùng.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND IsActive = 1)
        THROW 57895, N'Kho không tồn tại hoặc đang ngừng dùng trong Site.', 1;

    DECLARE @Slots TABLE (SlotId int PRIMARY KEY);
    INSERT @Slots (SlotId)
    SELECT s.SlotId
    FROM dbo.FVN_Rack AS r
    JOIN dbo.FVN_Slot AS s ON s.SiteCode = r.SiteCode AND s.RackId = r.RackId AND s.IsActive = 1
    WHERE r.SiteCode = @SiteCode AND r.WarehouseId = @WarehouseId AND r.IsActive = 1;

    /* The area of a Kho that already holds stock cannot be relabelled: the stock rows keep their Location and state. */
    DECLARE @LocationNo nvarchar(100);
    SELECT @LocationNo = IfsLocationNo FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId;
    IF @LocationNo IS NOT NULL
       AND EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot AS a JOIN @Slots AS t ON t.SlotId = a.SlotId
                   WHERE a.SiteCode = @SiteCode AND a.IsActive = 1 AND (@AreaCode IS NULL OR a.AreaCode <> @AreaCode))
       AND EXISTS (SELECT 1 FROM MES.FVN_InventoryBalance WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND OnHandQty > 0)
        THROW 57896, N'Kho đang có tồn ở Location của nó nên không đổi hoặc bỏ vùng được. Chuyển hết tồn đi (hoặc dùng Kho khác) rồi đổi vùng.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF @AreaCode IS NULL
            UPDATE a SET a.IsActive = 0
            FROM dbo.FVN_InventoryAreaSlot AS a WITH (UPDLOCK, HOLDLOCK)
            JOIN @Slots AS t ON t.SlotId = a.SlotId
            WHERE a.SiteCode = @SiteCode AND a.IsActive = 1;
        ELSE
        BEGIN
            UPDATE a SET a.AreaCode = @AreaCode, a.IsActive = 1
            FROM dbo.FVN_InventoryAreaSlot AS a WITH (UPDLOCK, HOLDLOCK)
            JOIN @Slots AS t ON t.SlotId = a.SlotId
            WHERE a.SiteCode = @SiteCode AND (a.AreaCode <> @AreaCode OR a.IsActive = 0);

            INSERT dbo.FVN_InventoryAreaSlot (SiteCode, SlotId, AreaCode, IsActive, CreatedBy)
            SELECT @SiteCode, t.SlotId, @AreaCode, 1, @ActorCode
            FROM @Slots AS t
            WHERE NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot AS x WHERE x.SiteCode = @SiteCode AND x.SlotId = t.SlotId);
        END;
        COMMIT TRANSACTION;
        SELECT COUNT(*) AS SlotsUpdated FROM @Slots;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ------------------------------------------------------------------ 6. Assign: the area of a Slot must equal the area of its Kho */
ALTER PROCEDURE MES.usp_FVN_SlotMesLocation_Assign
    @SiteCode   nvarchar(30),
    @SlotId     int,
    @AreaCode   varchar(8),
    @LocationNo nvarchar(100) = NULL,   /* kept for old callers; if given it must equal the Location of the Slot's Kho */
    @ActorCode  nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @AreaCode = UPPER(LTRIM(RTRIM(ISNULL(@AreaCode, ''))));
    SET @LocationNo = NULLIF(LTRIM(RTRIM(ISNULL(@LocationNo, N''))), N'');
    IF @SiteCode = N'' OR @SlotId IS NULL THROW 57833, N'SiteCode và SlotId là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 57834, N'ActorCode là bắt buộc.', 1;
    IF @AreaCode NOT IN ('PART', 'WIP') THROW 57835, N'Vùng kho phải là PART hoặc WIP.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 57837, N'Site chưa được khai báo (dbo.FVN_PCTPSite) hoặc đang ngừng dùng.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.vw_FVN_SlotMesLocationStatus WHERE SiteCode = @SiteCode AND SlotId = @SlotId)
        THROW 57838, N'Slot không tồn tại, đang ngừng dùng hoặc thuộc Rack / Kho đang ngừng dùng.', 1;

    DECLARE @WarehouseId int, @WhLoc nvarchar(100);
    SELECT @WarehouseId = w.WarehouseId, @WhLoc = w.IfsLocationNo
    FROM dbo.FVN_Slot AS s
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
    JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
    WHERE s.SiteCode = @SiteCode AND s.SlotId = @SlotId;
    IF @LocationNo IS NOT NULL AND (@WhLoc IS NULL OR @LocationNo <> @WhLoc)
        THROW 57877, N'Location IFS do Kho quyết định, không gán riêng cho Slot. Chọn Location cho Kho ở màn Map Kho PCTP ↔ Kho IFS.', 1;
    IF EXISTS (SELECT 1
               FROM dbo.FVN_Slot AS o
               JOIN dbo.FVN_Rack AS ro ON ro.SiteCode = o.SiteCode AND ro.RackId = o.RackId AND ro.IsActive = 1
               JOIN dbo.FVN_InventoryAreaSlot AS ao ON ao.SiteCode = o.SiteCode AND ao.SlotId = o.SlotId AND ao.IsActive = 1
               WHERE o.SiteCode = @SiteCode AND o.IsActive = 1 AND ro.WarehouseId = @WarehouseId
                 AND o.SlotId <> @SlotId AND ao.AreaCode <> @AreaCode)
        THROW 57897, N'Kho này đã có Slot thuộc vùng khác. Mỗi Kho chỉ một vùng: dùng MES.usp_FVN_Warehouse_SetArea để đổi vùng cho cả Kho.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        /* One slot belongs to exactly one area. */
        UPDATE dbo.FVN_InventoryAreaSlot WITH (UPDLOCK, HOLDLOCK)
           SET AreaCode = @AreaCode, IsActive = 1
         WHERE SiteCode = @SiteCode AND SlotId = @SlotId;
        IF @@ROWCOUNT = 0
            INSERT dbo.FVN_InventoryAreaSlot (SiteCode, SlotId, AreaCode, IsActive, CreatedBy)
            VALUES (@SiteCode, @SlotId, @AreaCode, 1, @ActorCode);

        /* Make sure the derived Location row of this Slot matches the Kho (covers Slots created before the Kho Location was chosen). */
        IF @WhLoc IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.FVN_SlotMesLocation WHERE SiteCode = @SiteCode AND SlotId = @SlotId AND LocationNo = @WhLoc AND IsPrimary = 1 AND IsActive = 1)
            EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode = @SiteCode, @WarehouseId = @WarehouseId, @ActorCode = @ActorCode;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ------------------------------------------------------------------ 7. a new Slot inherits the Kho Location AND the Kho area */
ALTER TRIGGER dbo.TR_FVN_Slot_InheritWarehouseLocation
ON dbo.FVN_Slot
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.FVN_SlotMesLocation (SiteCode, SlotId, LocationNo, IsPrimary, IsActive, CreatedBy)
    SELECT i.SiteCode, i.SlotId, w.IfsLocationNo, 1, 1, N'TRIGGER:WAREHOUSE_LOCATION'
    FROM inserted AS i
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = i.SiteCode AND r.RackId = i.RackId
    JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId AND w.IsActive = 1 AND w.IfsLocationNo IS NOT NULL
    WHERE i.IsActive = 1
      AND NOT EXISTS (SELECT 1 FROM dbo.FVN_SlotMesLocation AS x WHERE x.SiteCode = i.SiteCode AND x.SlotId = i.SlotId AND x.LocationNo = w.IfsLocationNo);

    /* 096: the Kho has one area; copy it when the other active Slots of the Kho agree on exactly one. */
    INSERT dbo.FVN_InventoryAreaSlot (SiteCode, SlotId, AreaCode, IsActive, CreatedBy)
    SELECT i.SiteCode, i.SlotId, k.AreaCode, 1, N'TRIGGER:WAREHOUSE_AREA'
    FROM inserted AS i
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = i.SiteCode AND r.RackId = i.RackId
    CROSS APPLY
    (
        SELECT MIN(a.AreaCode) AS AreaCode, COUNT(DISTINCT a.AreaCode) AS AreaCount
        FROM dbo.FVN_Slot AS s2
        JOIN dbo.FVN_Rack AS r2 ON r2.SiteCode = s2.SiteCode AND r2.RackId = s2.RackId AND r2.IsActive = 1
        JOIN dbo.FVN_InventoryAreaSlot AS a ON a.SiteCode = s2.SiteCode AND a.SlotId = s2.SlotId AND a.IsActive = 1
        WHERE s2.SiteCode = i.SiteCode AND s2.IsActive = 1 AND r2.WarehouseId = r.WarehouseId AND s2.SlotId <> i.SlotId
    ) AS k
    WHERE i.IsActive = 1 AND k.AreaCount = 1
      AND NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot AS x WHERE x.SiteCode = i.SiteCode AND x.SlotId = i.SlotId);
END;
GO

/* ------------------------------------------------------------------ 8. consumers that multiplied stock */
/* 8a. 019 slot save: compare against the whole Location (all Slots that share it) */
ALTER PROCEDURE dbo.usp_FVN_Slot_SaveLots
        @SiteCode nvarchar(30),
        @SlotId int,
        @Lots dbo.FVN_SlotLotTableType READONLY
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        DECLARE @LocationNo nvarchar(100), @LockResult int;
        DECLARE @LockResource nvarchar(255);

        IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL
            THROW 51910, 'SiteCode is required.', 1;

        IF NOT EXISTS
        (
            SELECT 1 FROM dbo.FVN_Slot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsActive=1
        )
            THROW 51911, 'Slot does not exist or is inactive for this SiteCode.', 1;

        SELECT @LocationNo=LocationNo
        FROM dbo.FVN_SlotMesLocation
        WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsPrimary=1 AND IsActive=1;

        IF @LocationNo IS NULL
            THROW 51912, 'Slot has no active primary MES location mapping.', 1;

        IF EXISTS (SELECT 1 FROM @Lots WHERE Quantity < 0)
            THROW 51913, 'SlotLot quantity cannot be negative.', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM IFS.FVN_InventoryPart p
                WHERE p.SiteCode=@SiteCode AND p.PartNo=l.ItemCode
            )
        )
            THROW 51914, 'A SlotLot item does not exist in IFS for the supplied SiteCode.', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_MaterialLot ml
                WHERE ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            )
        )
            THROW 51915, 'A SlotLot LOT has no canonical MES.FVN_MaterialLot identity.', 1;

        /* 096: slots of one Kho share one Location, so saves are serialized per Location, not per Slot. */
        SET @LockResource = N'PCTP_SLOT_SAVE:' + @SiteCode + N':' + @LocationNo;

        BEGIN TRY
            BEGIN TRANSACTION;

            EXEC @LockResult=sys.sp_getapplock
                @Resource=@LockResource,
                @LockMode='Exclusive',
                @LockOwner='Transaction',
                @LockTimeout=10000;

            IF @LockResult < 0
                THROW 51916, 'Could not acquire the slot save lock.', 1;

            /* Compare the entire new slot projection with canonical MES on-hand.
               Compare aggregate by (SiteCode, PartNo, MaterialLotId), not QR rows. */
            DECLARE @NewProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );
            DECLARE @MesProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT l.ItemCode, ml.MaterialLotId, SUM(CONVERT(decimal(19,6),l.Quantity))
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            GROUP BY l.ItemCode, ml.MaterialLotId;

            /* 096: the MES balance is per Location; when several Slots share it, the saved Slot must be compared together
               with the LOT rows that the OTHER Slots of the same Location already hold. One Slot per Location: nothing is added. */
            DECLARE @OtherSlots TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );
            INSERT INTO @OtherSlots (PartNo, MaterialLotId, Qty)
            SELECT ml.PartNo, ml.MaterialLotId, SUM(CONVERT(decimal(19,6),sl.Quantity))
            FROM dbo.FVN_SlotLot sl
            INNER JOIN dbo.FVN_SlotMesLocation om
                ON om.SiteCode=sl.SiteCode AND om.SlotId=sl.SlotId AND om.LocationNo=@LocationNo
               AND om.IsPrimary=1 AND om.IsActive=1
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=sl.SiteCode AND ml.PartNo=sl.ItemCode AND ml.LotNo=sl.LotNo
            WHERE sl.SiteCode=@SiteCode AND sl.SlotId<>@SlotId
            GROUP BY ml.PartNo, ml.MaterialLotId;

            UPDATE n SET n.Qty = n.Qty + o.Qty
            FROM @NewProjection n
            INNER JOIN @OtherSlots o ON o.PartNo=n.PartNo AND o.MaterialLotId=n.MaterialLotId;

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT o.PartNo, o.MaterialLotId, o.Qty
            FROM @OtherSlots o
            WHERE NOT EXISTS (SELECT 1 FROM @NewProjection n WHERE n.PartNo=o.PartNo AND n.MaterialLotId=o.MaterialLotId);

            INSERT INTO @MesProjection (PartNo, MaterialLotId, Qty)
            SELECT b.PartNo, b.MaterialLotId, SUM(b.OnHandQty)
            FROM MES.FVN_InventoryBalance b WITH (UPDLOCK,HOLDLOCK)
            WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo
            GROUP BY b.PartNo, b.MaterialLotId;

            IF EXISTS
            (
                SELECT 1
                FROM @NewProjection n
                FULL OUTER JOIN @MesProjection m
                    ON m.PartNo=n.PartNo AND m.MaterialLotId=n.MaterialLotId
                WHERE ISNULL(n.Qty,0) <> ISNULL(m.Qty,0)
            )
                THROW 51917, 'SlotLot projection does not match MES.FVN_InventoryBalance. Post stock movement first.', 1;

            DELETE FROM dbo.FVN_SlotLot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId;

            INSERT INTO dbo.FVN_SlotLot
            (
                SiteCode, SlotId, ItemCode, LotNo, Quantity, TemCode, QrData,
                ImportDate, CreatedDate, NgaySX, SoPhieuTong, MaPhieu, MaterialLotId
            )
            SELECT
                @SiteCode, @SlotId, l.ItemCode, l.LotNo, l.Quantity, l.TemCode, l.QrData,
                l.ImportDate, GETDATE(), l.NgaySX, l.SoPhieuTong, l.MaPhieu, ml.MaterialLotId
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;
GO

/* 8b. 033 demand generator (live: 038 wraps it) */
ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand
  @ProductionPlanLineId bigint,@CreatedBy nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  DECLARE @SiteCode nvarchar(30),@ProductPartNo nvarchar(100),@PlanQty decimal(19,6),@PlanDate date;
  SELECT @SiteCode=l.SiteCode,@ProductPartNo=l.ProductPartNo,@PlanQty=l.PlannedQty,
   @PlanDate=ISNULL(l.ProductionDate,p.PlanDate)
  FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
  WHERE l.ProductionPlanLineId=@ProductionPlanLineId;
  IF @SiteCode IS NULL THROW 53320,'Production plan line not found.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId)
   THROW 53321,'Component demand has already been generated for this plan line.',1;
  DECLARE @BomCount int;
  SELECT @BomCount=COUNT(*)
  FROM IFS.FVN_BomHeader h
  JOIN IFS.FVN_BomAlternative a ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
   AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
  WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
   AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
   AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
  IF @BomCount=0 THROW 53322,'No effective IFS BOM alternative exists for the planned product/date.',1;
  IF @BomCount>1 THROW 53323,'More than one effective IFS BOM alternative exists; engineering selection is required.',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @EngChgLevel nvarchar(24),@BomTypeDb nvarchar(80),@AlternativeNo nvarchar(80),@DemandId bigint;
   SELECT TOP(1) @EngChgLevel=h.EngChgLevel,@BomTypeDb=h.BomTypeDb,@AlternativeNo=a.AlternativeNo
   FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
    ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
   WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
    AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
    AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
   INSERT MES.FVN_ComponentDemandHeader(SiteCode,ProductionPlanLineId,ProductPartNo,PlannedQty,
    BomEngChgLevel,BomTypeDb,AlternativeNo,CreatedBy)
   VALUES(@SiteCode,@ProductionPlanLineId,@ProductPartNo,@PlanQty,@EngChgLevel,@BomTypeDb,@AlternativeNo,@CreatedBy);
   SET @DemandId=SCOPE_IDENTITY();

   ;WITH Required AS(
    SELECT c.ComponentPartNo,
     SUM(CONVERT(decimal(19,6),c.QtyPerAssembly*@PlanQty)) AS RequiredQty,
     MAX(CONVERT(nvarchar(40),ip.UnitMeas)) AS UomCode,
     MAX(CONVERT(nvarchar(40),c.OperationNo)) AS OperationNo
    FROM IFS.FVN_BomComponent c
    JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.ComponentContract AND ip.PartNo=c.ComponentPartNo
    WHERE c.SiteCode=@SiteCode AND c.PartNo=@ProductPartNo
     AND c.EngChgLevel=@EngChgLevel AND c.BomTypeDb=@BomTypeDb AND c.AlternativeNo=@AlternativeNo
     AND c.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
     AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)))
     AND c.QtyPerAssembly>0
    GROUP BY c.ComponentPartNo
   )
   INSERT MES.FVN_ComponentDemandLine(ComponentDemandId,SiteCode,ComponentPartNo,RequiredQty,
    PartAvailableQty,NetRequiredQty,UomCode,OperationNo)
   SELECT @DemandId,@SiteCode,r.ComponentPartNo,r.RequiredQty,
    ISNULL(stock.AvailableQty,0),
    CASE WHEN r.RequiredQty-ISNULL(stock.AvailableQty,0)>0 THEN r.RequiredQty-ISNULL(stock.AvailableQty,0) ELSE 0 END,
    r.UomCode,r.OperationNo
   FROM Required r
   OUTER APPLY(
    SELECT SUM(b.OnHandQty-b.ReservedQty) AS AvailableQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=loc.SiteCode AND la.LocationNo=loc.LocationNo AND la.AreaCount=1 AND la.AreaCode='PART'
    WHERE b.SiteCode=@SiteCode AND b.PartNo=r.ComponentPartNo AND b.StockState='AVAILABLE'
   ) stock;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId)
    THROW 53324,'IFS BOM has no usable inventory component rows for this Site.',1;
   UPDATE MES.FVN_ComponentDemandHeader SET Status='FULFILLED'
    WHERE ComponentDemandId=@DemandId
     AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine
       WHERE ComponentDemandId=@DemandId AND NetRequiredQty>0);
   COMMIT;
   SELECT @DemandId AS ComponentDemandId,COUNT(*) AS ComponentCount
   FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId;
  END TRY
  BEGIN CATCH
   IF XACT_STATE()<>0 ROLLBACK;
   THROW;
  END CATCH
 END
GO

/* 8c. 034 demand generator V2: patched only if the live definition is the 034 one (038 replaces it with a wrapper) */
IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NOT NULL
   AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2')) LIKE N'%SourceAreaCode%'
    EXEC(N'ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemandV2
  @ProductionPlanLineId bigint,@CreatedBy nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  DECLARE @SiteCode nvarchar(30),@ProductPartNo nvarchar(100),@PlanQty decimal(19,6),@PlanDate date;
  SELECT @SiteCode=l.SiteCode,@ProductPartNo=l.ProductPartNo,@PlanQty=l.PlannedQty,
   @PlanDate=ISNULL(l.ProductionDate,p.PlanDate)
  FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
  WHERE l.ProductionPlanLineId=@ProductionPlanLineId;
  IF @SiteCode IS NULL THROW 53405,''Production plan line not found.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId)
   THROW 53406,''Component demand has already been generated for this plan line.'',1;
  DECLARE @BomCount int;
  SELECT @BomCount=COUNT(*) FROM IFS.FVN_BomHeader h
  JOIN IFS.FVN_BomAlternative a ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
   AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
  WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
   AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
   AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
  IF @BomCount=0 THROW 53407,''No effective IFS BOM exists for this product/date.'',1;
  IF @BomCount>1 THROW 53408,''More than one effective IFS BOM alternative exists.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @Eng nvarchar(24),@BomType nvarchar(80),@Alt nvarchar(80),@DemandId bigint;
   SELECT TOP(1) @Eng=h.EngChgLevel,@BomType=h.BomTypeDb,@Alt=a.AlternativeNo
   FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
    ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
   WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
    AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
    AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
   INSERT MES.FVN_ComponentDemandHeader(SiteCode,ProductionPlanLineId,ProductPartNo,PlannedQty,
    BomEngChgLevel,BomTypeDb,AlternativeNo,CreatedBy)
   VALUES(@SiteCode,@ProductionPlanLineId,@ProductPartNo,@PlanQty,@Eng,@BomType,@Alt,@CreatedBy);
   SET @DemandId=SCOPE_IDENTITY();
   ;WITH Required AS(
    SELECT c.ComponentPartNo,
     SUM(CONVERT(decimal(19,6),c.QtyPerAssembly*@PlanQty)) RequiredQty,
     MAX(CONVERT(nvarchar(40),ip.UnitMeas)) UomCode,
     MAX(CONVERT(nvarchar(40),c.OperationNo)) OperationNo,
     CASE WHEN MAX(CASE WHEN pol.PartNo IS NOT NULL THEN 1 ELSE 0 END)=1 THEN ''MAKE'' ELSE ''BUY'' END SupplyMode,
     CASE WHEN MAX(CASE WHEN pol.PartNo IS NOT NULL THEN 1 ELSE 0 END)=1
      THEN MAX(pol.OutputLotType) ELSE ''PART'' END SourceAreaCode
    FROM IFS.FVN_BomComponent c
    JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.ComponentContract AND ip.PartNo=c.ComponentPartNo
    LEFT JOIN MES.FVN_ProductionPartPolicy pol ON pol.SiteCode=@SiteCode
     AND pol.PartNo=c.ComponentPartNo AND pol.IsActive=1
    WHERE c.SiteCode=@SiteCode AND c.PartNo=@ProductPartNo AND c.EngChgLevel=@Eng
     AND c.BomTypeDb=@BomType AND c.AlternativeNo=@Alt
     AND c.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
     AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)))
     AND c.QtyPerAssembly>0
    GROUP BY c.ComponentPartNo
   )
   INSERT MES.FVN_ComponentDemandLine(ComponentDemandId,SiteCode,ComponentPartNo,RequiredQty,
    PartAvailableQty,NetRequiredQty,UomCode,OperationNo,SupplyMode,SourceAreaCode)
   SELECT @DemandId,@SiteCode,r.ComponentPartNo,r.RequiredQty,ISNULL(stock.AvailableQty,0),
    CASE WHEN r.RequiredQty-ISNULL(stock.AvailableQty,0)>0 THEN r.RequiredQty-ISNULL(stock.AvailableQty,0) ELSE 0 END,
    r.UomCode,r.OperationNo,r.SupplyMode,r.SourceAreaCode
   FROM Required r
   OUTER APPLY(
    SELECT SUM(b.OnHandQty-b.ReservedQty) AvailableQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=loc.SiteCode AND la.LocationNo=loc.LocationNo
     AND la.AreaCount=1 AND la.AreaCode=r.SourceAreaCode
    WHERE b.SiteCode=@SiteCode AND b.PartNo=r.ComponentPartNo
      AND b.StockState=CASE WHEN r.SourceAreaCode=''WIP'' THEN ''WIP'' ELSE ''AVAILABLE'' END
   ) stock;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId)
    THROW 53409,''IFS BOM has no usable inventory component rows for this Site.'',1;
   UPDATE MES.FVN_ComponentDemandHeader SET Status=''FULFILLED''
    WHERE ComponentDemandId=@DemandId AND NOT EXISTS(
     SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId AND NetRequiredQty>0);
   COMMIT;
   SELECT @DemandId ComponentDemandId,COUNT(*) ComponentCount
   FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');
GO

/* 8d. 082 component flow grid / summary */
ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Grid
    @SiteCode nvarchar(30),
    @FromDate date = NULL,
    @ToDate   date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55220, 'SiteCode is required.', 1;

    ;WITH Stock AS
    (
        -- Tồn theo MaterialLot và khu (PART / WIP); cùng cách nối với 033 / ComponentStockRepository.
        SELECT b.SiteCode, b.MaterialLotId,
               SUM(CASE WHEN la.AreaCode = 'PART' AND b.StockState = 'AVAILABLE' THEN b.OnHandQty ELSE 0 END) AS PartOnHandQty,
               SUM(CASE WHEN la.AreaCode = 'WIP'  THEN b.OnHandQty ELSE 0 END) AS WipOnHandQty
        FROM MES.FVN_InventoryBalance b
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCount = 1
        WHERE b.SiteCode = @SiteCode AND b.StockState IN ('AVAILABLE', 'WIP')
        GROUP BY b.SiteCode, b.MaterialLotId
    ),
    Issued AS
    (
        SELECT il.MaterialLotId, SUM(il.Quantity) AS IssuedToWipQty, MAX(i.IssuedAtUtc) AS LastIssuedAtUtc
        FROM MES.FVN_ComponentIssueLine il
        JOIN MES.FVN_ComponentIssue i ON i.ComponentIssueId = il.ComponentIssueId AND i.Status = 'POSTED'
        WHERE i.SiteCode = @SiteCode
        GROUP BY il.MaterialLotId
    ),
    OpenDemand AS
    (
        -- Nhu cầu sản xuất còn thiếu cấp theo PartNo.
        SELECT h.SiteCode, dl.ComponentPartNo AS PartNo,
               SUM(CASE WHEN dl.NetRequiredQty - dl.IssuedQty > 0 THEN dl.NetRequiredQty - dl.IssuedQty ELSE 0 END) AS OutstandingQty
        FROM MES.FVN_ComponentDemandHeader h
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
        WHERE h.SiteCode = @SiteCode AND h.Status IN ('OPEN', 'PARTIAL')
        GROUP BY h.SiteCode, dl.ComponentPartNo
    ),
    Base AS
    (
        SELECT po.PurchaseOrderId, po.PurchaseOrderNo, po.SiteCode, po.Status AS PoStatus, po.OrderDate,
               pol.PurchaseOrderLineId, pol.[LineNo], pol.PartNo, pol.PartDescription, pol.UnitCode,
               pol.OrderQty, pol.ReceivedQty AS PoLineReceivedQty,
               cl.ComponentLotId, cl.LotNo, cl.Status AS LotStatus,
               cl.IssuedQty AS LotQty, cl.ReceivedQty AS LotReceivedQty, cl.MaterialLotId,
               CONVERT(bit, CASE WHEN cl.ComponentLotId IS NOT NULL AND EXISTS
                   (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory y
                    WHERE y.ComponentLotId = cl.ComponentLotId AND y.ActionCode = 'INITIAL_PRINT') THEN 1 ELSE 0 END) AS IsPrinted,
               ISNULL(s.PartOnHandQty, 0) AS PartOnHandQty,
               ISNULL(s.WipOnHandQty, 0)  AS WipOnHandQty,
               ISNULL(iss.IssuedToWipQty, 0) AS IssuedToWipQty,
               ISNULL(od.OutstandingQty, 0)  AS DemandOutstandingQty,
               rc.LastReceivedAtUtc, iss.LastIssuedAtUtc
        FROM MES.FVN_ComponentPurchaseOrder po
        JOIN MES.FVN_ComponentPurchaseOrderLine pol ON pol.PurchaseOrderId = po.PurchaseOrderId
        LEFT JOIN MES.FVN_ComponentLot cl ON cl.PurchaseOrderLineId = pol.PurchaseOrderLineId AND cl.Status <> 'CANCELLED'
        LEFT JOIN Stock s ON s.SiteCode = po.SiteCode AND s.MaterialLotId = cl.MaterialLotId
        LEFT JOIN Issued iss ON iss.MaterialLotId = cl.MaterialLotId
        LEFT JOIN OpenDemand od ON od.SiteCode = po.SiteCode AND od.PartNo = pol.PartNo
        OUTER APPLY
        (
            SELECT MAX(r.ReceivedAtUtc) AS LastReceivedAtUtc
            FROM MES.FVN_ComponentReceiptLine r WHERE r.ComponentLotId = cl.ComponentLotId
        ) rc
        WHERE po.SiteCode = @SiteCode
          AND po.Status <> 'CANCELLED'
          AND (@FromDate IS NULL OR po.OrderDate >= @FromDate)
          AND (@ToDate   IS NULL OR po.OrderDate <= @ToDate)
    ),
    Staged AS
    (
        SELECT b.*,
               CASE
                   WHEN b.ComponentLotId IS NULL THEN N'PO'
                   WHEN b.IssuedToWipQty > 0 AND b.PartOnHandQty <= 0 THEN N'STOCK'
                   WHEN b.IssuedToWipQty > 0 THEN N'ISSUE'
                   WHEN b.LotReceivedQty > 0 AND b.DemandOutstandingQty > 0 THEN N'REQUEST'
                   WHEN b.LotReceivedQty > 0 THEN N'RECEIPT'
                   ELSE N'LABEL'
               END AS FlowStage
        FROM Base b
    )
    SELECT st.PurchaseOrderId, st.PurchaseOrderNo, st.PurchaseOrderLineId, st.ComponentLotId, st.MaterialLotId,
           CASE WHEN st.LotNo IS NULL THEN st.PurchaseOrderNo + N' / ' + CONVERT(nvarchar(10), st.[LineNo])
                ELSE st.PurchaseOrderNo + N' / ' + st.LotNo END AS PoLotKey,
           st.LotNo, st.PartNo, st.PartDescription, st.SiteCode,
           st.PoStatus, st.LotStatus, st.IsPrinted,
           CASE WHEN st.ComponentLotId IS NULL THEN st.OrderQty ELSE st.LotQty END AS Qty,
           ISNULL(st.UnitCode, N'pcs') AS UnitCode,
           CASE WHEN st.ComponentLotId IS NULL THEN st.PoLineReceivedQty ELSE st.LotReceivedQty END AS ReceivedQty,
           st.PartOnHandQty, st.WipOnHandQty, st.IssuedToWipQty, st.DemandOutstandingQty,
           CONVERT(date, COALESCE(st.LastIssuedAtUtc, st.LastReceivedAtUtc, CONVERT(datetime2(3), st.OrderDate))) AS TransactionDate,
           st.FlowStage,
           CASE st.FlowStage
               WHEN N'PO'      THEN N'Nhà cung cấp → PO'
               WHEN N'LABEL'   THEN N'Tem thùng / pallet'
               WHEN N'RECEIPT' THEN N'Nhập → Kho PART'
               WHEN N'REQUEST' THEN N'Kho PART → Yêu cầu SX'
               WHEN N'ISSUE'   THEN N'Kho PART → WIP'
               ELSE N'WIP / Sản xuất' END AS LocationText,
           CASE
               WHEN st.ComponentLotId IS NULL THEN N'Đang chuẩn bị'
               WHEN st.IssuedToWipQty > 0 AND st.PartOnHandQty <= 0 THEN N'Đã xuất đủ'
               WHEN st.IssuedToWipQty > 0 THEN N'Đã xuất một phần'
               WHEN st.LotReceivedQty >= st.LotQty THEN N'Đã nhập kho'
               WHEN st.LotReceivedQty > 0 THEN N'Nhập một phần'
               WHEN st.IsPrinted = 1 THEN N'Đã in tem, chờ nhập'
               ELSE N'Chờ in tem' END AS MaterialStatus,
           CASE
               WHEN st.LotStatus = 'BLOCKED' THEN N'LOT đang bị khoá'
               WHEN st.ComponentLotId IS NOT NULL AND st.LotReceivedQty > 0 AND st.LotReceivedQty < st.LotQty
                    THEN N'Nhận thiếu so với tem'
               WHEN st.ComponentLotId IS NOT NULL AND st.LotReceivedQty = 0 AND st.IsPrinted = 0
                    AND st.PoStatus IN ('RELEASED', 'PARTIALLY_RECEIVED') THEN N'Chờ in tem'
               WHEN st.LotReceivedQty > 0 AND st.IssuedToWipQty = 0 AND st.DemandOutstandingQty > 0
                    AND st.PartOnHandQty < st.DemandOutstandingQty THEN N'Thiếu linh kiện cho yêu cầu SX'
               WHEN st.WipOnHandQty > 0 THEN N'Tồn WIP chưa tiêu hao'
               ELSE NULL END AS Warning,
           CASE
               WHEN st.PoStatus IN ('DRAFT', 'VALIDATED') THEN N'Chuẩn bị'
               WHEN st.PoStatus = 'CLOSED' THEN N'Hoàn thành'
               WHEN st.LotStatus = 'BLOCKED' THEN N'Tạm dừng'
               WHEN st.ComponentLotId IS NOT NULL AND st.LotReceivedQty > 0 AND st.IssuedToWipQty > 0 AND st.PartOnHandQty <= 0
                    AND st.WipOnHandQty <= 0 THEN N'Hoàn thành'
               WHEN st.IssuedToWipQty > 0 THEN N'Đang chạy'
               WHEN st.ComponentLotId IS NOT NULL AND st.LotReceivedQty > 0 THEN N'Đang chạy'
               ELSE N'Chờ xử lý' END AS StatusText
    FROM Staged st
    ORDER BY st.OrderDate DESC, st.PurchaseOrderNo, st.[LineNo], st.LotNo;
END;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Summary
    @SiteCode nvarchar(30),
    @FromDate date = NULL,
    @ToDate   date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55230, 'SiteCode is required.', 1;

    DECLARE @OpenDemands int = 0, @ShortLines int = 0, @DemandsReady int = 0;
    DECLARE @Issues int = 0, @PartQty decimal(19,6) = 0, @WipQty decimal(19,6) = 0;

    ;WITH D AS
    (
        SELECT h.ComponentDemandId,
               SUM(CASE WHEN dl.NetRequiredQty - dl.IssuedQty > 0 THEN 1 ELSE 0 END) AS OpenLines,
               SUM(CASE WHEN dl.NetRequiredQty - dl.IssuedQty > 0
                         AND dl.PartAvailableQty < dl.NetRequiredQty - dl.IssuedQty THEN 1 ELSE 0 END) AS ShortLines
        FROM MES.FVN_ComponentDemandHeader h
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = h.ComponentDemandId
        JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = h.ProductionPlanLineId
        JOIN MES.FVN_ProductionPlan pp ON pp.ProductionPlanId = pl.ProductionPlanId
        WHERE h.SiteCode = @SiteCode AND h.Status IN ('OPEN', 'PARTIAL')
          AND (@FromDate IS NULL OR ISNULL(pl.ProductionDate, pp.PlanDate) >= @FromDate)
          AND (@ToDate   IS NULL OR ISNULL(pl.ProductionDate, pp.PlanDate) <= @ToDate)
        GROUP BY h.ComponentDemandId
    )
    SELECT @OpenDemands = ISNULL(SUM(CASE WHEN OpenLines > 0 THEN 1 ELSE 0 END), 0),
           @ShortLines  = ISNULL(SUM(CASE WHEN ShortLines > 0 THEN 1 ELSE 0 END), 0),
           @DemandsReady = ISNULL(SUM(CASE WHEN OpenLines > 0 AND ShortLines = 0 THEN 1 ELSE 0 END), 0)
    FROM D;

    SELECT @Issues = COUNT_BIG(*)
    FROM MES.FVN_ComponentIssue i
    WHERE i.SiteCode = @SiteCode AND i.Status = 'POSTED'
      AND (@FromDate IS NULL OR CONVERT(date, i.IssuedAtUtc) >= @FromDate)
      AND (@ToDate   IS NULL OR CONVERT(date, i.IssuedAtUtc) <= @ToDate);

    SELECT @PartQty = ISNULL(SUM(CASE WHEN la.AreaCode = 'PART' AND b.StockState = 'AVAILABLE' THEN b.OnHandQty ELSE 0 END), 0),
           @WipQty  = ISNULL(SUM(CASE WHEN la.AreaCode = 'WIP'  THEN b.OnHandQty ELSE 0 END), 0)
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCount = 1
    WHERE b.SiteCode = @SiteCode AND b.StockState IN ('AVAILABLE', 'WIP');

    SELECT @OpenDemands AS OpenDemandCount,
           @ShortLines  AS ShortDemandCount,
           @DemandsReady AS ReadyDemandCount,
           @Issues      AS PostedIssueCount,
           @PartQty     AS PartOnHandQty,
           @WipQty      AS WipOnHandQty;
END;
GO

/* 8e. 021 slot inventory view (used by 088 FG flow) */
ALTER VIEW dbo.vFVN_PCTP_SlotInventory
    AS
    SELECT
        w.SiteCode,
        w.WarehouseId,
        w.Name AS WarehouseName,
        r.RackId,
        r.RackName,
        s.SlotId,
        s.SlotNumber,
        lm.LocationNo,
        b.PartNo,
        ip.Description AS PartDescription,
        ip.UnitMeas,
        ml.MaterialLotId,
        ml.LotNo,
        ml.ManufacturedDate,
        ml.ExpiryDate,
        b.StockState,
        b.OnHandQty,
        b.ReservedQty,
        b.OnHandQty-b.ReservedQty AS AvailableQty,
        s.IsOccupied,
        s.IsActive AS SlotIsActive
    FROM
    (
        /* 096: one representative Slot per MES Location. Stock is kept per Location, so showing it on every Slot of the Kho multiplied it. */
        SELECT x.SiteCode, x.SlotId
        FROM
        (
            SELECT m.SiteCode, m.SlotId,
                   ROW_NUMBER() OVER (PARTITION BY m.SiteCode, m.LocationNo
                                      ORDER BY CASE WHEN a.SlotId IS NULL THEN 1 ELSE 0 END, m.SlotId) AS rn
            FROM dbo.FVN_SlotMesLocation m
            INNER JOIN dbo.FVN_Slot s2 ON s2.SiteCode=m.SiteCode AND s2.SlotId=m.SlotId AND s2.IsActive=1
            LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=m.SiteCode AND a.SlotId=m.SlotId AND a.IsActive=1
            WHERE m.IsPrimary=1 AND m.IsActive=1
        ) x
        WHERE x.rn=1
    ) rep
    INNER JOIN dbo.FVN_Slot s ON s.SiteCode=rep.SiteCode AND s.SlotId=rep.SlotId
    INNER JOIN dbo.FVN_Rack r
        ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
    INNER JOIN dbo.FVN_Warehouse w
        ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
    INNER JOIN dbo.FVN_SlotMesLocation lm
        ON lm.SiteCode=s.SiteCode AND lm.SlotId=s.SlotId
       AND lm.IsPrimary=1 AND lm.IsActive=1
    INNER JOIN MES.FVN_InventoryBalance b
        ON b.SiteCode=lm.SiteCode AND b.LocationNo=lm.LocationNo
    INNER JOIN MES.FVN_MaterialLot ml
        ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo
       AND ml.MaterialLotId=b.MaterialLotId
    INNER JOIN IFS.FVN_InventoryPart ip
        ON ip.SiteCode=b.SiteCode AND ip.PartNo=b.PartNo;
GO

/* 8f. 088 FG flow grid: location text shows the Kho */
ALTER PROCEDURE MES.usp_FVN_FgFlow_Grid
    @SiteCode     nvarchar(30),
    @FromDate     date = NULL,
    @ToDate       date = NULL,
    @DayStartHour tinyint = 6
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55310, 'SiteCode is required.', 1;
    IF @DayStartHour > 23 THROW 55311, 'DayStartHour must be 0..23.', 1;

    DECLARE @Now datetime = GETDATE();
    DECLARE @BizToday date = CONVERT(date, DATEADD(HOUR, -@DayStartHour, @Now));
    SET @FromDate = ISNULL(@FromDate, @BizToday);
    SET @ToDate   = ISNULL(@ToDate, @FromDate);

    CREATE TABLE #Out
    (
        FlowStage nvarchar(12) NOT NULL, RowKey nvarchar(600) NULL, SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(500) NULL, DeliveryDate date NULL, DueAt datetime NULL,
        PartNo nvarchar(500) NULL, PartDescription nvarchar(500) NULL, LotNo nvarchar(500) NULL,
        Qty decimal(19,4) NULL, LocationText nvarchar(300) NULL,
        StatusCode nvarchar(30) NULL, StatusText nvarchar(100) NULL,
        IsLate bit NOT NULL DEFAULT (0), FifoState nvarchar(12) NULL,
        DocKey nvarchar(1000) NULL, DocLines int NULL, DocOkLines int NULL, DocOkPercent decimal(5,1) NULL,
        Warning nvarchar(2000) NULL,
        OnHandQty decimal(19,4) NULL, ReservedQty decimal(19,4) NULL, AvailableQty decimal(19,4) NULL,
        HangChoGiaoId int NULL, DeliveryRowId bigint NULL, ReturnSlipId int NULL
    );

    /* ---- FG stock per lot (FG area slots only) */
    SELECT v.SiteCode, v.PartNo, MAX(v.PartDescription) AS PartDescription, v.MaterialLotId, v.LotNo, v.ManufacturedDate,
           SUM(v.OnHandQty) AS OnHandQty, SUM(v.ReservedQty) AS ReservedQty, SUM(v.AvailableQty) AS AvailableQty,
           MIN(v.WarehouseName) AS LocationText
    INTO #Fg
    FROM dbo.vFVN_PCTP_SlotInventory v
    JOIN dbo.FVN_InventoryAreaSlot ar
      ON ar.SiteCode = v.SiteCode AND ar.SlotId = v.SlotId AND ar.AreaCode = N'FG' AND ar.IsActive = 1
    WHERE v.SiteCode = @SiteCode AND v.StockState = N'AVAILABLE' AND v.SlotIsActive = 1
    GROUP BY v.SiteCode, v.PartNo, v.MaterialLotId, v.LotNo, v.ManufacturedDate;

    /* ---- IFS delivery order lines (MP + SP snapshots) in the date range.
       The raw text column is aliased NgayGiaoRaw: SQL Server column names are case-insensitive, so keeping NGAYGIAO next to the
       parsed NgayGiao made SELECT l.*, d.NgayGiao INTO #L fail with "Column names in each table must be unique". */
    SELECT x.* INTO #Lines FROM
    (
        SELECT SiteCode, CONVERT(nvarchar(8), N'IFS') AS Src, SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO AS NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG WHERE SiteCode = @SiteCode
        UNION ALL
        SELECT SiteCode, N'IFS_SP', SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO AS NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG_SP WHERE SiteCode = @SiteCode
    ) x;

    SELECT l.*, d.NgayGiao, g.Hh, g.Mm
    INTO #L
    FROM #Lines l
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(date, l.NgayGiaoRaw, 103), TRY_CONVERT(date, l.NgayGiaoRaw)) AS NgayGiao) d
    CROSS APPLY (SELECT REPLACE(REPLACE(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(l.GIOGIAO, N''))), N'''', N''), N'H', N''), N'h', N''), N' ', N'') AS G) s
    CROSS APPLY (SELECT
            CASE WHEN s.G = N'' OR s.G LIKE N'%,%' OR s.G LIKE N'%+%' THEN NULL
                 ELSE TRY_CONVERT(int, CASE WHEN CHARINDEX(N':', s.G) > 0 THEN LEFT(s.G, CHARINDEX(N':', s.G) - 1) ELSE s.G END) END AS Hh,
            CASE WHEN CHARINDEX(N':', s.G) > 0 THEN TRY_CONVERT(int, SUBSTRING(s.G, CHARINDEX(N':', s.G) + 1, 2)) ELSE 0 END AS Mm) g
    WHERE d.NgayGiao BETWEEN @FromDate AND @ToDate;

    SELECT l.*,
           CASE WHEN l.Hh BETWEEN 0 AND 23 AND l.Mm BETWEEN 0 AND 59
                THEN DATEADD(DAY, CASE WHEN l.Hh < @DayStartHour THEN 1 ELSE 0 END,
                             DATEADD(MINUTE, l.Hh * 60 + l.Mm, CONVERT(datetime, l.NgayGiao)))
                ELSE DATEADD(HOUR, @DayStartHour, CONVERT(datetime, DATEADD(DAY, 1, l.NgayGiao))) END AS DueAt,
           CASE WHEN ISNULL(del.NgRows, 0) > 0 THEN N'NG'
                WHEN ISNULL(del.OkRows, 0) > 0 THEN N'OK'
                WHEN UPPER(LTRIM(RTRIM(ISNULL(l.STATUSDOC, N'')))) = N'NG' THEN N'NG'
                WHEN ISNULL(del.SavedRows, 0) > 0 THEN N'ISSUED'
                ELSE N'PENDING' END AS LineState,
           dbo.FVN_fn_DeliveryKey(l.SiteCode, l.NgayGiao, l.GIOGIAO, l.PO_NO, l.PO_ITEM) AS DocKey
    INTO #LD
    FROM #L l
    OUTER APPLY
    (
        SELECT COUNT(*) AS SavedRows,
               SUM(CASE WHEN UPPER(LTRIM(RTRIM(u.STATUSDOC))) = N'OK' THEN 1 ELSE 0 END) AS OkRows,
               SUM(CASE WHEN UPPER(LTRIM(RTRIM(u.STATUSDOC))) = N'NG' THEN 1 ELSE 0 END) AS NgRows
        FROM dbo.FVN_LUUPHIEUGIAOHANG u
        WHERE u.SiteCode = l.SiteCode AND u.MAHANG = l.MAHANG
          AND ISNULL(u.CUA, N'') = ISNULL(l.CUA, N'') AND ISNULL(u.TRUYEN, N'') = ISNULL(l.TRUYEN, N'')
          AND CONVERT(date, u.NGAYGIAO) = l.NgayGiao AND ISNULL(u.GIOGIAO, N'') = ISNULL(l.GIOGIAO, N'')
          AND ISNULL(CONVERT(nvarchar(20), u.STT), N'') = ISNULL(l.STT, N'')
          /* PO is part of the key; a saved row without PO (legacy save) still matches on the other columns. */
          AND (NULLIF(LTRIM(RTRIM(u.PO_NO)), N'') IS NULL
               OR (ISNULL(LTRIM(RTRIM(u.PO_NO)), N'') = ISNULL(LTRIM(RTRIM(l.PO_NO)), N'')
                   AND ISNULL(LTRIM(RTRIM(u.PO_ITEM)), N'') = ISNULL(LTRIM(RTRIM(l.PO_ITEM)), N'')))
    ) del;

    /* ---- 01 ORDER */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, DueAt, PartNo, PartDescription, LotNo, Qty,
                 StatusCode, StatusText, IsLate, DocKey, DocLines, DocOkLines, DocOkPercent, Warning)
    SELECT N'ORDER', ld.Src + N':' + CONVERT(nvarchar(20), ld.SnapshotRowId), ld.SiteCode,
           ISNULL(ld.CUSTOMER_NO, ld.CUA), ld.NgayGiao, ld.DueAt, ISNULL(ld.PartNo, ld.MAHANG), ld.TENHANG, ld.LOT,
           ld.SOLUONG, ld.LineState,
           CASE ld.LineState WHEN N'OK' THEN N'Giao OK' WHEN N'NG' THEN N'Giao NG' WHEN N'ISSUED' THEN N'Đã xuất kho' ELSE N'Chưa giao' END,
           CONVERT(bit, CASE WHEN ld.LineState = N'PENDING' AND ld.DueAt < @Now THEN 1 ELSE 0 END),
           ld.DocKey,
           COUNT(*) OVER (PARTITION BY ld.DocKey),
           SUM(CASE WHEN ld.LineState = N'OK' THEN 1 ELSE 0 END) OVER (PARTITION BY ld.DocKey),
           CONVERT(decimal(5,1), 100.0 * SUM(CASE WHEN ld.LineState = N'OK' THEN 1 ELSE 0 END) OVER (PARTITION BY ld.DocKey)
                                 / NULLIF(COUNT(*) OVER (PARTITION BY ld.DocKey), 0)),
           CASE WHEN ld.LineState = N'PENDING' AND ld.DueAt < @Now THEN N'Trễ giờ giao ' + CONVERT(nvarchar(16), ld.DueAt, 120)
                WHEN ld.LineState = N'NG' THEN N'Dòng giao NG' END
    FROM #LD ld;

    /* ---- 02 FIFO: one row per pick detail of the pending queue, only for Site/PartNo with EnforceFifo = 1 */
    SELECT h.Id AS HangChoGiaoId, h.DinhDanhPhieuGiao, h.PartNo, pd.LotNo, pd.Quantity,
           ml.MaterialLotId AS PickedLotId, ml.ManufacturedDate AS PickedDate,
           CONVERT(bit, CASE WHEN fc.EnforceFifo = 1 THEN 1 ELSE 0 END) AS Enforce
    INTO #Pick
    FROM dbo.FVN_HangChoGiao h
    JOIN dbo.FVN_HangChoGiaoPickDetail pd ON pd.SiteCode = h.SiteCode AND pd.HangChoGiaoId = h.Id
    LEFT JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode = pd.SiteCode AND ml.PartNo = pd.PartNo
     AND (ml.MaterialLotId = pd.MaterialLotId OR (pd.MaterialLotId IS NULL AND ml.LotNo = pd.LotNo))
    LEFT JOIN dbo.FVN_ItemFifoConfig fc ON fc.SiteCode = h.SiteCode AND fc.PartNo = pd.PartNo
    WHERE h.SiteCode = @SiteCode AND h.TrangThai IN (N'ChoGiao', N'DangGiao');

    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, StatusCode, StatusText, FifoState, Warning, HangChoGiaoId)
    SELECT N'FIFO', ISNULL(p.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), p.HangChoGiaoId)), @SiteCode, p.PartNo,
           ip.Description, p.LotNo, p.Quantity,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'Đạt FIFO' ELSE N'Sai thứ tự LOT' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NOT NULL THEN N'Phải xuất LOT ' + o.OldestLotNo + N' trước LOT ' + p.LotNo END,
           p.HangChoGiaoId
    FROM #Pick p
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = p.PartNo
    OUTER APPLY
    (
        /* Oldest FG lot that is still available and older than the picked lot. A picked lot without a
           ManufacturedDate sorts last (9999-12-31); ties are broken by MaterialLotId. */
        SELECT TOP (1) f.LotNo AS OldestLotNo
        FROM #Fg f
        WHERE f.PartNo = p.PartNo
          AND f.AvailableQty > 0
          AND f.MaterialLotId <> ISNULL(p.PickedLotId, -1)
          AND (ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')) < ISNULL(p.PickedDate, CONVERT(date, '99991231'))
               OR (ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')) = ISNULL(p.PickedDate, CONVERT(date, '99991231'))
                   AND f.MaterialLotId < ISNULL(p.PickedLotId, 9223372036854775807)))
        ORDER BY ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')), f.MaterialLotId
    ) o
    WHERE p.Enforce = 1;

    /* ---- 03 QUEUE: hàng chờ giao còn mở */
    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, LocationText, StatusCode, StatusText, Warning, HangChoGiaoId)
    SELECT N'QUEUE', ISNULL(h.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), h.Id)), h.SiteCode, h.PartNo, ip.Description,
           ISNULL(h.LotThung, h.LotGoc), h.SoLuong, f.LocationText, h.TrangThai,
           ISNULL(lb.LabelVi, h.TrangThai) + N' · ' + h.LoaiYeuCauGiao,
           NULL, h.Id
    FROM dbo.FVN_HangChoGiao h
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = h.PartNo
    LEFT JOIN #Fg f ON f.PartNo = h.PartNo AND f.MaterialLotId = h.MaterialLotId
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb
      ON lb.ProcessCode = N'HANG_CHO_GIAO'
     AND lb.StatusValue = CASE h.TrangThai WHEN N'ChoGiao' THEN 1 WHEN N'DangGiao' THEN 2 WHEN N'DaGiao' THEN 3 WHEN N'Huy' THEN 90 END
    WHERE h.SiteCode = @SiteCode AND h.TrangThai IN (N'ChoGiao', N'DangGiao');

    /* ---- 04 ISSUED: phiếu giao đã lưu trong khoảng ngày */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, PartNo, PartDescription, LotNo, Qty,
                 StatusCode, StatusText, DocKey, DeliveryRowId, Warning)
    SELECT N'ISSUED', N'LUU:' + CONVERT(nvarchar(20), u.DeliveryRowId), u.SiteCode,
           ISNULL(u.CustomerCode, u.CUA), CONVERT(date, u.NGAYGIAO), ISNULL(u.PartNo, u.MAHANG), u.TENHANG, u.LOT, u.SOLUONG,
           UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N'')))),
           CASE UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N''))))
                WHEN N'OK' THEN N'Giao OK' WHEN N'NG' THEN N'Giao NG' ELSE N'Đã xuất kho' END,
           dbo.FVN_fn_DeliveryKey(u.SiteCode, CONVERT(date, u.NGAYGIAO), u.GIOGIAO, u.PO_NO, u.PO_ITEM),
           u.DeliveryRowId,
           CASE WHEN UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N'')))) = N'NG' THEN N'Dòng giao NG' END
    FROM dbo.FVN_LUUPHIEUGIAOHANG u
    WHERE u.SiteCode = @SiteCode AND CONVERT(date, u.NGAYGIAO) BETWEEN @FromDate AND @ToDate;

    /* ---- 05 RETURN: phiếu trả hàng còn mở + phiếu xử lý bất thường còn mở */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, PartNo, LotNo, Qty, StatusCode, StatusText, ReturnSlipId)
    SELECT N'RETURN', N'TRA:' + t.SoPhieu, t.SiteCode, t.CustomerNo, CONVERT(date, t.NgayPhatHanh), ct.PartNo, ct.LotNo,
           ISNULL(ct.Qty, 0), CONVERT(nvarchar(30), t.Status), ISNULL(lb.LabelVi, CONVERT(nvarchar(30), t.Status)), t.Id
    FROM dbo.FVN_PhieuTraHang t
    OUTER APPLY (SELECT MIN(c.PartNo) AS PartNo, MIN(c.LotNo) AS LotNo, SUM(c.SoLuong) AS Qty
                 FROM dbo.FVN_PhieuTraHangCT c WHERE c.SiteCode = t.SiteCode AND c.PhieuTraHangId = t.Id) ct
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb ON lb.ProcessCode = N'PHIEU_TRA_HANG' AND lb.StatusValue = t.Status
    WHERE t.SiteCode = @SiteCode AND t.Status NOT IN (100, 900);

    INSERT #Out (FlowStage, RowKey, SiteCode, DeliveryDate, PartNo, LotNo, Qty, StatusCode, StatusText, Warning, ReturnSlipId)
    SELECT N'RETURN', N'XLBT:' + x.SoPhieu, x.SiteCode, CONVERT(date, x.CreatedAt), x.MaSanPham, x.SoLoLoi, x.SoLuongLoi,
           CONVERT(nvarchar(30), x.Status), ISNULL(lb.LabelVi, CONVERT(nvarchar(30), x.Status)), x.NoiDungBatThuong, x.Id
    FROM dbo.FVN_PhieuXuLyBatThuong x
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb ON lb.ProcessCode = N'QT_CHUNG' AND lb.StatusValue = x.Status
    WHERE x.SiteCode = @SiteCode AND x.Status NOT IN (100, 900);

    /* ---- 06 STOCK: tồn thành phẩm theo LOT trong kho FG */
    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, LocationText, StatusCode, StatusText,
                 OnHandQty, ReservedQty, AvailableQty)
    SELECT N'STOCK', N'FG:' + f.PartNo + N'|' + ISNULL(f.LotNo, N''), f.SiteCode, f.PartNo, f.PartDescription, f.LotNo,
           f.AvailableQty, f.LocationText, N'FG',
           CASE WHEN f.AvailableQty > 0 THEN N'Còn khả dụng' ELSE N'Đã giữ chỗ hết' END,
           f.OnHandQty, f.ReservedQty, f.AvailableQty
    FROM #Fg f
    WHERE f.OnHandQty > 0;

    SELECT FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, DueAt, PartNo, PartDescription, LotNo, Qty, LocationText,
           StatusCode, StatusText, IsLate, FifoState, DocKey, DocLines, DocOkLines, DocOkPercent, Warning,
           OnHandQty, ReservedQty, AvailableQty, HangChoGiaoId, DeliveryRowId, ReturnSlipId
    FROM #Out
    ORDER BY CASE FlowStage WHEN N'ORDER' THEN 1 WHEN N'FIFO' THEN 2 WHEN N'QUEUE' THEN 3 WHEN N'ISSUED' THEN 4
                            WHEN N'RETURN' THEN 5 ELSE 6 END,
             IsLate DESC, DueAt, RowKey;
END;
GO

/* ------------------------------------------------------------------ 9. stock per LOT x Location */
IF OBJECT_ID(N'MES.vw_FVN_LotLocationStock', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_LotLocationStock AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_LotLocationStock
AS
/* One row per MES.FVN_InventoryBalance row (Site, Part, LOT, Location, StockState): never multiplied by Slots.
   AreaCode: PART / WIP / FG from the Location's Kho, NO_AREA when no Slot of the Location has an area, MULTI_AREA when the Location mixes areas. */
SELECT b.SiteCode, b.PartNo, b.MaterialLotId, ml.LotNo,
       b.LocationNo, loc.Description AS LocationDescription, loc.WarehouseCode AS IfsWarehouseCode,
       CASE WHEN la.LocationNo IS NULL THEN 'NO_AREA' WHEN la.AreaCount > 1 THEN 'MULTI_AREA' ELSE la.AreaCode END AS AreaCode,
       CASE WHEN la.WarehouseCount = 1 THEN la.WarehouseId END AS WarehouseId,
       CASE WHEN la.WarehouseCount = 1 THEN w.Name END AS WarehouseName,
       b.StockState, b.OnHandQty, b.ReservedQty, b.OnHandQty - b.ReservedQty AS AvailableQty, b.UpdatedAtUtc
FROM MES.FVN_InventoryBalance AS b
JOIN MES.FVN_MaterialLot AS ml ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
LEFT JOIN MES.FVN_IfsInventoryLocation AS loc ON loc.SiteCode = b.SiteCode AND loc.LocationNo = b.LocationNo
LEFT JOIN MES.vw_FVN_LocationArea AS la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
LEFT JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = la.SiteCode AND w.WarehouseId = la.WarehouseId;
GO

IF OBJECT_ID(N'MES.vw_FVN_LotAreaStock', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_LotAreaStock AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_LotAreaStock
AS
/* One row per LOT: how much is in PART, how much was moved to WIP, FG, and what sits in a Location without a clear area. */
SELECT SiteCode, PartNo, MaterialLotId, LotNo,
       SUM(CASE WHEN AreaCode = 'PART' THEN OnHandQty ELSE 0 END) AS PartOnHandQty,
       SUM(CASE WHEN AreaCode = 'WIP'  THEN OnHandQty ELSE 0 END) AS WipOnHandQty,
       SUM(CASE WHEN AreaCode = 'FG'   THEN OnHandQty ELSE 0 END) AS FgOnHandQty,
       SUM(CASE WHEN AreaCode IN ('NO_AREA', 'MULTI_AREA') THEN OnHandQty ELSE 0 END) AS UnmappedOnHandQty,
       SUM(OnHandQty) AS TotalOnHandQty,
       SUM(ReservedQty) AS TotalReservedQty
FROM MES.vw_FVN_LotLocationStock
GROUP BY SiteCode, PartNo, MaterialLotId, LotNo;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '096')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('096', N'One area and one IFS Location per Kho; stock joins collapsed to one row per Location; LOT x Location stock views');
GO

/* ------------------------------------------------------------------ post-checks (read only) */
SELECT SiteCode, AreaStatus, COUNT(*) AS Warehouses
FROM MES.vw_FVN_WarehouseAreaStatus GROUP BY SiteCode, AreaStatus ORDER BY SiteCode, AreaStatus;
/* every Kho that is NOT 'OK' with the reason; fix with MES.usp_FVN_Warehouse_SetLocation / usp_FVN_Warehouse_SetArea */
SELECT SiteCode, WarehouseId, WarehouseName, IfsLocationNo, SlotCount, SlotsWithArea, AreaCount, AreaCode, AreaStatus
FROM MES.vw_FVN_WarehouseAreaStatus WHERE AreaStatus <> 'OK' ORDER BY SiteCode, WarehouseName;
/* stock views must add up to the balance table (Difference = 0) */
SELECT (SELECT ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance) AS BalanceOnHand,
       (SELECT ISNULL(SUM(OnHandQty), 0) FROM MES.vw_FVN_LotLocationStock) AS LotLocationOnHand,
       (SELECT ISNULL(SUM(OnHandQty), 0) FROM MES.FVN_InventoryBalance)
     - (SELECT ISNULL(SUM(OnHandQty), 0) FROM MES.vw_FVN_LotLocationStock) AS Difference;
GO
