/* Rollback of migration 212: restores the 086 view and the 096 Assign procedure. Run in FVN_PCTP. NOT EXECUTED: test on a disposable copy first. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 59735,N'Rollback 212 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='212') THROW 59736,N'Migration 212 chưa được áp dụng.',1;
GO
SET QUOTED_IDENTIFIER ON;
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
       w.IfsLocationNo AS WarehouseLocationNo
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
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='212';
GO
