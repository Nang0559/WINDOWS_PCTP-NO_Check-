/*
 Migration 212: Map Slot <-> Vung kho (PART / WIP / FG) works for the virtual A0 Kho and takes the area from the Kho.

 Why (found by reading 083 / 086 / 096 / 127 together):
   * 127 created one virtual A0 Kho per area (KHO_AO_PART / KHO_AO_WIP / KHO_AO_NHAP_LOAT = FG) with a RACK_AO slot, and stores the area of a Kho in
     dbo.FVN_Warehouse.AreaCode. But MES.usp_FVN_SlotMesLocation_Assign (096) still accepted only PART / WIP, so the FG A0 (KHO_AO_NHAP_LOAT) could never be
     mapped, and the screen made the user pick the area by hand although the Kho already has one ("vung ?").
   * The status view had no Kho area / A0 flag, so the screen could not tell WHY an A0 slot was not READY (A0 has no IFS Location until the Kho is mapped,
     yet MES.usp_FVN_ComponentReceipt_Post (062) needs an active primary slot location).

 Changes:
   - MES.vw_FVN_SlotMesLocationStatus : same columns as 086 + WarehouseAreaCode + IsVirtualA0 (appended at the end).
   - MES.usp_FVN_SlotMesLocation_Assign : @AreaCode is optional. NULL / '' = the area of the Slot's Kho (FVN_Warehouse.AreaCode, 127). PART / WIP / FG accepted.
                                         A value that differs from the Kho area is refused (57898). A Kho without an area gets the chosen one.
                                         All 096 guards stay (57897 other Slots of the Kho in another area, 57877 location belongs to the Kho).
 SQL Server 2016 RTM compatible (stub + ALTER). Apply after 211. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59730, 'Migration 212 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '211')
    THROW 59731, 'Migration 211 must be registered before 212.', 1;
IF COL_LENGTH(N'dbo.FVN_Warehouse', N'AreaCode') IS NULL
    THROW 59732, 'dbo.FVN_Warehouse.AreaCode (migration 127) is missing.', 1;
GO

SET QUOTED_IDENTIFIER ON;
GO

ALTER VIEW MES.vw_FVN_SlotMesLocationStatus
AS
SELECT s.SiteCode, s.SlotId, w.Name AS WarehouseName, r.RackName, s.SlotNumber,
       ar.AreaCode,
       sm.LocationNo, loc.WarehouseCode AS LocationWarehouseCode, loc.LocationGroupCode, loc.Description AS LocationDescription,
       CASE WHEN ar.AreaCode IS NULL THEN 'NO_AREA'
            WHEN sm.LocationNo IS NULL THEN 'NO_LOCATION'
            WHEN loc.LocationNo IS NULL OR loc.IsActive = 0 THEN 'LOCATION_INACTIVE'
            ELSE 'READY' END AS MapStatus,
       w.IfsWarehouseCode AS WarehouseIfsCode,
       CASE WHEN w.IfsWarehouseCode IS NULL THEN 'NO_IFS_MAP'
            WHEN loc.LocationNo IS NOT NULL AND loc.WarehouseCode <> w.IfsWarehouseCode THEN 'WAREHOUSE_MISMATCH'
            WHEN w.IfsLocationNo IS NULL THEN 'NO_WH_LOCATION'
            WHEN sm.LocationNo IS NULL OR sm.LocationNo <> w.IfsLocationNo THEN 'OUT_OF_SYNC'
            ELSE 'OK' END AS WarehouseMapStatus,
       w.IfsLocationNo AS WarehouseLocationNo,
       w.AreaCode AS WarehouseAreaCode,
       CASE WHEN w.Name IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT') THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsVirtualA0
FROM dbo.FVN_Slot AS s
JOIN dbo.FVN_Rack AS r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId AND r.IsActive = 1
JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId AND w.IsActive = 1
LEFT JOIN dbo.FVN_InventoryAreaSlot AS ar ON ar.SiteCode = s.SiteCode AND ar.SlotId = s.SlotId AND ar.IsActive = 1
LEFT JOIN dbo.FVN_SlotMesLocation AS sm ON sm.SiteCode = s.SiteCode AND sm.SlotId = s.SlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1
LEFT JOIN MES.FVN_IfsInventoryLocation AS loc ON loc.SiteCode = sm.SiteCode AND loc.LocationNo = sm.LocationNo
WHERE s.IsActive = 1;
GO

ALTER PROCEDURE MES.usp_FVN_SlotMesLocation_Assign
    @SiteCode   nvarchar(30),
    @SlotId     int,
    @AreaCode   varchar(8) = NULL,      /* NULL / '' = area of the Slot's Kho (127). PART / WIP / FG accepted. */
    @LocationNo nvarchar(100) = NULL,   /* kept for old callers; if given it must equal the Location of the Slot's Kho */
    @ActorCode  nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @AreaCode = NULLIF(UPPER(LTRIM(RTRIM(ISNULL(@AreaCode, '')))), '');
    SET @LocationNo = NULLIF(LTRIM(RTRIM(ISNULL(@LocationNo, N''))), N'');
    IF @SiteCode = N'' OR @SlotId IS NULL THROW 57833, N'SiteCode và SlotId là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 57834, N'ActorCode là bắt buộc.', 1;
    IF @AreaCode IS NOT NULL AND @AreaCode NOT IN ('PART', 'WIP', 'FG') THROW 57835, N'Vùng kho phải là PART, WIP hoặc FG.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 57837, N'Site chưa được khai báo (dbo.FVN_PCTPSite) hoặc đang ngừng dùng.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.vw_FVN_SlotMesLocationStatus WHERE SiteCode = @SiteCode AND SlotId = @SlotId)
        THROW 57838, N'Slot không tồn tại, đang ngừng dùng hoặc thuộc Rack / Kho đang ngừng dùng.', 1;

    DECLARE @WarehouseId int, @WhLoc nvarchar(100), @WhArea varchar(8);
    SELECT @WarehouseId = w.WarehouseId, @WhLoc = w.IfsLocationNo, @WhArea = w.AreaCode
    FROM dbo.FVN_Slot AS s
    JOIN dbo.FVN_Rack AS r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
    JOIN dbo.FVN_Warehouse AS w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
    WHERE s.SiteCode = @SiteCode AND s.SlotId = @SlotId;

    IF @AreaCode IS NULL SET @AreaCode = @WhArea;
    IF @AreaCode IS NULL
        THROW 57899, N'Kho này chưa có vùng (PART / WIP / FG). Chọn vùng cho Slot hoặc gán vùng cho Kho trước.', 1;
    IF @WhArea IS NOT NULL AND @WhArea <> @AreaCode
        THROW 57898, N'Kho này thuộc một vùng khác. Slot phải cùng vùng với Kho (đổi vùng Kho bằng MES.usp_FVN_Warehouse_SetAreaCode).', 1;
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

        UPDATE dbo.FVN_InventoryAreaSlot WITH (UPDLOCK, HOLDLOCK)
           SET AreaCode = @AreaCode, IsActive = 1
         WHERE SiteCode = @SiteCode AND SlotId = @SlotId;
        IF @@ROWCOUNT = 0
            INSERT dbo.FVN_InventoryAreaSlot (SiteCode, SlotId, AreaCode, IsActive, CreatedBy)
            VALUES (@SiteCode, @SlotId, @AreaCode, 1, @ActorCode);

        /* A Kho without an area takes the one chosen for its Slot (keeps vw_FVN_WarehouseAreaAssignment consistent). */
        IF @WhArea IS NULL AND EXISTS (SELECT 1 FROM dbo.FVN_Area WHERE SiteCode = @SiteCode AND AreaCode = @AreaCode AND IsActive = 1)
            UPDATE dbo.FVN_Warehouse SET AreaCode = @AreaCode, ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = @ActorCode
             WHERE SiteCode = @SiteCode AND WarehouseId = @WarehouseId AND AreaCode IS NULL;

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

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '212')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('212', N'Map Slot: area from Kho, PART/WIP/FG, virtual A0 flag in vw_FVN_SlotMesLocationStatus');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '212';
GO
