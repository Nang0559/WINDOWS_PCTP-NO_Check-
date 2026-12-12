/*
 Migration 213: A0 of every Area (PART / WIP / FG) receives stock out of the box - no IFS Kho / Location has to be mapped for it.

 Why: 127 defines A0 as the default virtual slot of each Area ("A0 does not require an IFS Location"), but the stock ledger is keyed by Location:
   MES.usp_FVN_ComponentReceipt_Post (062) and dbo.usp_FVN_PCTP_PostStockMovement (025) read dbo.FVN_SlotMesLocation, and the balance / transaction /
   receipt-line / stocktake tables reference MES.FVN_IfsInventoryLocation by foreign key. A0 had no Location, so nothing could be received into it, and it
   could not be mapped by hand either (one IFS Kho maps to one PCTP Kho, 57859).

 What:
   - Virtual IFS Kho + Location per Site and Area: A0-PART / A0-WIP / A0-FG (SourceRowKey = 'VIRTUAL_A0', LocationType = 'VIRTUAL_A0').
   - KHO_AO_PART / KHO_AO_WIP / KHO_AO_NHAP_LOAT get IfsWarehouseCode + IfsLocationNo of their virtual Kho / Location (only when still empty - an existing
     manual map is never overwritten). Slot A0 then receives its FVN_SlotMesLocation through usp_FVN_Warehouse_SyncSlotLocations (086), so every existing
     consumer (receiving 062, ledger 025, stocktake 204-206, Map Slot status view) sees A0 as READY.
   - MES.usp_FVN_Area_EnsureA0Location(@SiteCode, @ActorCode): idempotent, call it for a new Site after MES.usp_FVN_Area_EnsureA0.
   - IFS.usp_ApplyInventoryLocationBatch (084): the "vanished from IFS -> IsActive = 0" step skips SourceRowKey = 'VIRTUAL_A0', otherwise the next
     INVENTORY_LOCATION sync would switch the virtual Locations off.
 Not changed: real Kho keep requiring a Location IFS; the virtual Kho / Location are never pushed to or read from IFS by this repository.
 SQL Server 2016 compatible. Apply after 212. Re-runnable. Rollback: Rollback/213_ROLLBACK.sql
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59740, 'Migration 213 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '212')
    THROW 59741, 'Migration 212 must be registered before 213.', 1;
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_SyncSlotLocations', N'P') IS NULL
   OR OBJECT_ID(N'IFS.usp_ApplyInventoryLocationBatch', N'P') IS NULL
   OR COL_LENGTH(N'dbo.FVN_Warehouse', N'IfsLocationNo') IS NULL
    THROW 59742, 'Migrations 084 / 086 (IFS location sync, Kho Location) are missing.', 1;
GO

/* ------------------------------------------------------------------ 1. keep IFS location sync away from the virtual Locations */
DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'IFS.usp_ApplyInventoryLocationBatch'));
DECLARE @Old nvarchar(100) = N'WHERE l.IsActive = 1';
DECLARE @New nvarchar(200) = N'WHERE l.IsActive = 1 AND ISNULL(l.SourceRowKey, N''x'') <> N''VIRTUAL_A0''';
IF CHARINDEX(N'VIRTUAL_A0', @Def) = 0
BEGIN
    IF CHARINDEX(@Old, @Def) = 0
        THROW 59743, 'Could not locate the deactivation step in IFS.usp_ApplyInventoryLocationBatch.', 1;
    SET @Def = STUFF(@Def, CHARINDEX(@Old, @Def), LEN(@Old), @New);
    SET @Def = STUFF(@Def, CHARINDEX(N'CREATE PROCEDURE', @Def), LEN(N'CREATE PROCEDURE'), N'ALTER PROCEDURE');
    EXEC (@Def);
END;
GO

/* ------------------------------------------------------------------ 2. idempotent per-Site seeding */
IF OBJECT_ID(N'MES.usp_FVN_Area_EnsureA0Location', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Area_EnsureA0Location AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Area_EnsureA0Location
    @SiteCode  nvarchar(30),
    @ActorCode nvarchar(100) = N'SYSTEM:A0'
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 59744, N'SiteCode là bắt buộc.', 1;

    DECLARE @A0 TABLE (WhName nvarchar(200) PRIMARY KEY, VirtualCode nvarchar(60) NOT NULL, AreaName nvarchar(20) NOT NULL);
    INSERT @A0 VALUES (N'KHO_AO_PART', N'A0-PART', N'PART'), (N'KHO_AO_WIP', N'A0-WIP', N'WIP'), (N'KHO_AO_NHAP_LOAT', N'A0-FG', N'FG');

    DECLARE @Own bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @Own = 1 BEGIN TRANSACTION;

        INSERT MES.FVN_IfsWarehouse (SiteCode, WarehouseCode, Description, IsActive, SourceRowKey)
        SELECT @SiteCode, a.VirtualCode, N'A0 ảo vùng ' + a.AreaName + N' (hệ thống, không đồng bộ từ IFS)', 1, N'VIRTUAL_A0'
        FROM @A0 a
        WHERE EXISTS (SELECT 1 FROM dbo.FVN_Warehouse w WHERE w.SiteCode = @SiteCode AND w.Name = a.WhName AND w.IsActive = 1)
          AND NOT EXISTS (SELECT 1 FROM MES.FVN_IfsWarehouse x WHERE x.SiteCode = @SiteCode AND x.WarehouseCode = a.VirtualCode);

        INSERT MES.FVN_IfsInventoryLocation (SiteCode, LocationNo, WarehouseCode, LocationGroupCode, LocationType, Description, IsActive, SourceRowKey)
        SELECT @SiteCode, a.VirtualCode, a.VirtualCode, NULL, N'VIRTUAL_A0', N'A0 ảo vùng ' + a.AreaName, 1, N'VIRTUAL_A0'
        FROM @A0 a
        WHERE EXISTS (SELECT 1 FROM MES.FVN_IfsWarehouse x WHERE x.SiteCode = @SiteCode AND x.WarehouseCode = a.VirtualCode)
          AND NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation l WHERE l.SiteCode = @SiteCode AND l.LocationNo = a.VirtualCode);

        /* a virtual row that someone switched off is switched back on (the sync skips them, but a manual edit may not) */
        UPDATE MES.FVN_IfsWarehouse SET IsActive = 1
         WHERE SiteCode = @SiteCode AND SourceRowKey = N'VIRTUAL_A0' AND IsActive = 0;
        UPDATE MES.FVN_IfsInventoryLocation SET IsActive = 1
         WHERE SiteCode = @SiteCode AND SourceRowKey = N'VIRTUAL_A0' AND IsActive = 0;

        /* map the A0 Kho only while it has no map of its own */
        UPDATE w SET w.IfsWarehouseCode = a.VirtualCode, w.IfsLocationNo = a.VirtualCode,
                     w.ModifiedAtUtc = SYSUTCDATETIME(), w.ModifiedBy = @ActorCode
        FROM dbo.FVN_Warehouse w
        JOIN @A0 a ON a.WhName = w.Name
        WHERE w.SiteCode = @SiteCode AND w.IsActive = 1
          AND w.IfsWarehouseCode IS NULL AND w.IfsLocationNo IS NULL
          AND EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation l WHERE l.SiteCode = @SiteCode AND l.LocationNo = a.VirtualCode AND l.IsActive = 1);

        DECLARE @WhId int;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT w.WarehouseId FROM dbo.FVN_Warehouse w JOIN @A0 a ON a.WhName = w.Name
            WHERE w.SiteCode = @SiteCode AND w.IsActive = 1 AND w.IfsLocationNo = a.VirtualCode;
        OPEN c; FETCH NEXT FROM c INTO @WhId;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode = @SiteCode, @WarehouseId = @WhId, @ActorCode = @ActorCode;
            FETCH NEXT FROM c INTO @WhId;
        END;
        CLOSE c; DEALLOCATE c;

        IF @Own = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @Own = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ------------------------------------------------------------------ 3. apply to every active Site */
DECLARE @Site nvarchar(30);
DECLARE s CURSOR LOCAL FAST_FORWARD FOR SELECT SiteCode FROM dbo.FVN_PCTPSite WHERE IsActive = 1;
OPEN s; FETCH NEXT FROM s INTO @Site;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC MES.usp_FVN_Area_EnsureA0Location @SiteCode = @Site, @ActorCode = N'MIGRATION:213';
    FETCH NEXT FROM s INTO @Site;
END;
CLOSE s; DEALLOCATE s;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '213')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('213', N'A0 of every Area has a virtual IFS Kho/Location so it receives stock by default');
GO
SELECT SiteCode, WarehouseName, RackName, SlotNumber, AreaCode, LocationNo, MapStatus, WarehouseMapStatus
FROM MES.vw_FVN_SlotMesLocationStatus WHERE IsVirtualA0 = 1 ORDER BY SiteCode, WarehouseName;
GO
