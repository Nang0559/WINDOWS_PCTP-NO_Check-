/* Rollback 249: restore SetAreaCode of 127, drop the trigger, view and EnsureA0Rack. A0 racks, Slot area / Location rows already created are KEPT (data, history). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59754, 'Rollback 249 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '249') THROW 59755, 'Migration 249 is not registered; nothing to roll back.', 1;
GO
IF OBJECT_ID(N'dbo.TR_FVN_Slot_InheritWarehouseAreaLocation', N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_Slot_InheritWarehouseAreaLocation;
GO
IF OBJECT_ID(N'MES.vw_FVN_WarehouseRackAreaStatus', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_WarehouseRackAreaStatus;
GO
ALTER PROCEDURE MES.usp_FVN_Warehouse_SetAreaCode @SiteCode nvarchar(30),@WarehouseId int,@AreaCode varchar(8),@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,''))));
 IF @SiteCode=N'' OR @WarehouseId<=0 THROW 57933,N'SiteCode / WarehouseId bắt buộc.',1;
 IF @AreaCode NOT IN('PART','WIP','FG') THROW 57934,N'AreaCode phải là PART, WIP hoặc FG.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_Area WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode AND IsActive=1) THROW 57935,N'Area không tồn tại tại Site.',1;
 IF EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId AND Name IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')) THROW 57937,N'Không đổi Area của A0 hệ thống.',1;
 IF EXISTS(SELECT 1 FROM dbo.FVN_Rack r JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1
 JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
 WHERE r.SiteCode=@SiteCode AND r.WarehouseId=@WarehouseId AND r.IsActive=1 AND a.AreaCode<>@AreaCode)
 THROW 57938,N'Area Warehouse khác Area Slot. Sửa Slot theo migration 096 trước.',1;
 UPDATE dbo.FVN_Warehouse SET AreaCode=@AreaCode,ModifiedAtUtc=SYSUTCDATETIME(),ModifiedBy=@ActorCode
 WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId AND IsActive=1;
 IF @@ROWCOUNT=0 THROW 57936,N'Warehouse không tồn tại / inactive.',1;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_EnsureA0Rack', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Warehouse_EnsureA0Rack;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '249';
GO
