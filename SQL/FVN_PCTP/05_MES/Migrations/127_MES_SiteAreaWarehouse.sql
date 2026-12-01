/*
127: SITE -> AREA -> WAREHOUSE -> RACK -> SLOT.
PART=Kho linh kiện, WIP=Kho sản xuất, FG=Kho thành phẩm.
AreaCode ở Warehouse dùng nhóm / bản đồ / data-scope; dbo.FVN_InventoryAreaSlot vẫn là Area của Slot theo migration 096.
A0 riêng từng Area; giữ nguyên FG A0 cũ. Run after 126 in FVN_PCTP; SQL Server 2016; re-runnable.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 57930,N'Migration 127 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='126') THROW 57931,N'Phải chạy 126 trước 127.',1;
IF OBJECT_ID(N'dbo.FVN_PCTPSite',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_Warehouse',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_Rack',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_Slot',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot',N'U') IS NULL THROW 57932,N'Thiếu bảng hierarchy / InventoryAreaSlot.',1;
GO
IF OBJECT_ID(N'dbo.FVN_Area',N'U') IS NULL
CREATE TABLE dbo.FVN_Area(
 SiteCode nvarchar(30) NOT NULL, AreaCode varchar(8) NOT NULL, AreaName nvarchar(100) NOT NULL,
 IsActive bit NOT NULL CONSTRAINT DF_FVN_Area_Active DEFAULT(1),
 CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Area_Created DEFAULT(SYSUTCDATETIME()),
 CONSTRAINT PK_FVN_Area PRIMARY KEY(SiteCode,AreaCode),
 CONSTRAINT FK_FVN_Area_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
 CONSTRAINT CK_FVN_Area_Code CHECK(AreaCode IN('PART','WIP','FG')));
GO
IF COL_LENGTH(N'dbo.FVN_Warehouse',N'AreaCode') IS NULL ALTER TABLE dbo.FVN_Warehouse ADD AreaCode varchar(8) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_Warehouse_Area')
 ALTER TABLE dbo.FVN_Warehouse WITH CHECK ADD CONSTRAINT FK_FVN_Warehouse_Area
 FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_Warehouse') AND name=N'IX_FVN_Warehouse_Area')
 CREATE INDEX IX_FVN_Warehouse_Area ON dbo.FVN_Warehouse(SiteCode,AreaCode,IsActive,WarehouseId);
GO
INSERT dbo.FVN_Area(SiteCode,AreaCode,AreaName)
SELECT s.SiteCode,v.AreaCode,v.AreaName FROM dbo.FVN_PCTPSite s
CROSS JOIN(VALUES('PART',N'Kho linh kiện'),('WIP',N'Kho sản xuất'),('FG',N'Kho thành phẩm'))v(AreaCode,AreaName)
WHERE s.IsActive=1 AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Area a WHERE a.SiteCode=s.SiteCode AND a.AreaCode=v.AreaCode);
GO
IF OBJECT_ID(N'dbo.TR_FVN_PCTPSite_SeedAreas',N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_PCTPSite_SeedAreas;
GO
CREATE TRIGGER dbo.TR_FVN_PCTPSite_SeedAreas ON dbo.FVN_PCTPSite AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 INSERT dbo.FVN_Area(SiteCode,AreaCode,AreaName)
 SELECT i.SiteCode,v.AreaCode,v.AreaName FROM inserted i
 CROSS JOIN(VALUES('PART',N'Kho linh kiện'),('WIP',N'Kho sản xuất'),('FG',N'Kho thành phẩm'))v(AreaCode,AreaName)
 WHERE i.IsActive=1 AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Area a WHERE a.SiteCode=i.SiteCode AND a.AreaCode=v.AreaCode);
END;
GO
/* Backfill only unambiguous existing Warehouse area; unknown stays NULL for manual assignment. */
;WITH a AS(
 SELECT w.SiteCode,w.WarehouseId,COUNT(DISTINCT x.AreaCode) AreaCount,MIN(ISNULL(x.AreaCode,'')) AreaCode,
        COUNT(DISTINCT s.SlotId) SlotCount,COUNT(DISTINCT CASE WHEN x.SlotId IS NOT NULL THEN s.SlotId END) AreaSlotCount
 FROM dbo.FVN_Warehouse w JOIN dbo.FVN_Rack r ON r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.IsActive=1
 JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1
 LEFT JOIN dbo.FVN_InventoryAreaSlot x ON x.SiteCode=s.SiteCode AND x.SlotId=s.SlotId AND x.IsActive=1
 WHERE w.IsActive=1 GROUP BY w.SiteCode,w.WarehouseId)
UPDATE w SET AreaCode=a.AreaCode FROM dbo.FVN_Warehouse w JOIN a ON a.SiteCode=w.SiteCode AND a.WarehouseId=w.WarehouseId
WHERE w.AreaCode IS NULL AND a.AreaCount=1 AND a.SlotCount=a.AreaSlotCount;
GO
UPDATE dbo.FVN_Warehouse SET AreaCode='FG' WHERE AreaCode IS NULL AND Name=N'KHO_AO_NHAP_LOAT' AND IsActive=1;
GO
/* A0 per site: legacy FG name is retained. A0 does not require an IFS Location. */
DECLARE @A0 TABLE(AreaCode varchar(8),WhName nvarchar(200));
INSERT @A0 VALUES('FG',N'KHO_AO_NHAP_LOAT'),('PART',N'KHO_AO_PART'),('WIP',N'KHO_AO_WIP');
DECLARE @Site nvarchar(30),@Area varchar(8),@WhName nvarchar(200),@WhId int,@RackId int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT s.SiteCode,a.AreaCode,a.WhName FROM dbo.FVN_PCTPSite s CROSS JOIN @A0 a WHERE s.IsActive=1;
OPEN c; FETCH NEXT FROM c INTO @Site,@Area,@WhName;
WHILE @@FETCH_STATUS=0
BEGIN
 SELECT @WhId=WarehouseId FROM dbo.FVN_Warehouse WHERE SiteCode=@Site AND Name=@WhName;
 IF @WhId IS NULL BEGIN
  INSERT dbo.FVN_Warehouse(SiteCode,Name,IsActive,CreatedBy,AreaCode) VALUES(@Site,@WhName,1,N'MIGRATION:127',@Area);
  SET @WhId=SCOPE_IDENTITY();
 END ELSE UPDATE dbo.FVN_Warehouse SET AreaCode=@Area,IsActive=1 WHERE SiteCode=@Site AND WarehouseId=@WhId;
 SELECT @RackId=RackId FROM dbo.FVN_Rack WHERE SiteCode=@Site AND WarehouseId=@WhId AND RackName=N'RACK_AO';
 IF @RackId IS NULL BEGIN
  INSERT dbo.FVN_Rack(SiteCode,WarehouseId,RackName,RackRowCount,ColumnCount,IsActive) VALUES(@Site,@WhId,N'RACK_AO',1,1,1);
  SET @RackId=SCOPE_IDENTITY();
 END;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot WHERE SiteCode=@Site AND RackId=@RackId AND SlotNumber=1)
  INSERT dbo.FVN_Slot(SiteCode,RackId,SlotNumber,IsOccupied,Capacity,Quantity,IsActive) VALUES(@Site,@RackId,1,0,999999999,0,1);
 INSERT dbo.FVN_InventoryAreaSlot(SiteCode,SlotId,AreaCode,IsActive,CreatedBy)
 SELECT @Site,s.SlotId,@Area,1,N'MIGRATION:127' FROM dbo.FVN_Slot s JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
 WHERE s.SiteCode=@Site AND r.WarehouseId=@WhId AND r.RackName=N'RACK_AO'
 AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot x WHERE x.SiteCode=s.SiteCode AND x.SlotId=s.SlotId);
 UPDATE x SET AreaCode=@Area,IsActive=1 FROM dbo.FVN_InventoryAreaSlot x JOIN dbo.FVN_Slot s ON s.SiteCode=x.SiteCode AND s.SlotId=x.SlotId
 JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
 WHERE x.SiteCode=@Site AND r.WarehouseId=@WhId AND r.RackName=N'RACK_AO' AND x.AreaCode<>@Area;
 SET @WhId=NULL; SET @RackId=NULL;
 FETCH NEXT FROM c INTO @Site,@Area,@WhName;
END;
CLOSE c; DEALLOCATE c;
GO
/* Assign/change a physical Warehouse Area. Slot Area mismatch is rejected; A0 is system-reserved. */
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_SetAreaCode',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Warehouse_SetAreaCode AS RETURN 0;');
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
IF OBJECT_ID(N'MES.vw_FVN_SiteAreaWarehouseRack',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_SiteAreaWarehouseRack AS SELECT 1 X;');
GO
ALTER VIEW MES.vw_FVN_SiteAreaWarehouseRack AS
SELECT w.SiteCode,a.AreaCode,a.AreaName,w.WarehouseId,w.Name WarehouseName,w.IfsWarehouseCode,w.IfsLocationNo,
 r.RackId,r.RackName,r.RackRowCount,r.ColumnCount
FROM dbo.FVN_Warehouse w LEFT JOIN dbo.FVN_Area a ON a.SiteCode=w.SiteCode AND a.AreaCode=w.AreaCode
LEFT JOIN dbo.FVN_Rack r ON r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId WHERE w.IsActive=1;
GO
IF OBJECT_ID(N'MES.vw_FVN_WarehouseAreaAssignment',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_WarehouseAreaAssignment AS SELECT 1 X;');
GO
ALTER VIEW MES.vw_FVN_WarehouseAreaAssignment AS
SELECT w.SiteCode,w.WarehouseId,w.Name WarehouseName,w.AreaCode,x.SlotAreaCount,x.AreaCount,x.SlotAreaCode,
 CASE WHEN w.AreaCode IS NULL THEN 'UNASSIGNED' WHEN x.AreaCount>1 THEN 'MULTI_SLOT_AREA'
 WHEN x.AreaCount=0 THEN 'NO_SLOT_AREA' WHEN x.SlotAreaCode<>w.AreaCode THEN 'AREA_MISMATCH'
 WHEN x.SlotAreaCount<x.SlotCount THEN 'AREA_INCOMPLETE' ELSE 'OK' END AssignmentStatus
FROM dbo.FVN_Warehouse w OUTER APPLY(
 SELECT COUNT(DISTINCT s.SlotId) SlotCount,COUNT(DISTINCT CASE WHEN a.SlotId IS NOT NULL THEN s.SlotId END) SlotAreaCount,
 COUNT(DISTINCT a.AreaCode) AreaCount,MIN(ISNULL(a.AreaCode,'')) SlotAreaCode
 FROM dbo.FVN_Rack r JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1
 LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
 WHERE r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.IsActive=1)x WHERE w.IsActive=1;
GO
/* Reusable seed routines: new Sites receive all Areas and one A0 per Area. */
IF OBJECT_ID(N'MES.usp_FVN_Area_EnsureForSite',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Area_EnsureForSite AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Area_EnsureForSite @SiteCode nvarchar(30)
AS
BEGIN
 SET NOCOUNT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
  THROW 57947,N'Site không tồn tại hoặc không hoạt động.',1;
 INSERT dbo.FVN_Area(SiteCode,AreaCode,AreaName)
 SELECT @SiteCode,v.AreaCode,v.AreaName FROM(VALUES('PART',N'Kho linh kiện'),('WIP',N'Kho sản xuất'),('FG',N'Kho thành phẩm'))v(AreaCode,AreaName)
 WHERE NOT EXISTS(SELECT 1 FROM dbo.FVN_Area a WHERE a.SiteCode=@SiteCode AND a.AreaCode=v.AreaCode);
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Area_EnsureA0',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Area_EnsureA0 AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Area_EnsureA0 @SiteCode nvarchar(30)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 EXEC MES.usp_FVN_Area_EnsureForSite @SiteCode=@SiteCode;
 DECLARE @A0 TABLE(AreaCode varchar(8),WhName nvarchar(200));
 INSERT @A0 VALUES('FG',N'KHO_AO_NHAP_LOAT'),('PART',N'KHO_AO_PART'),('WIP',N'KHO_AO_WIP');
 UPDATE w SET AreaCode=a.AreaCode,IsActive=1
 FROM dbo.FVN_Warehouse w JOIN @A0 a ON a.WhName=w.Name
 WHERE w.SiteCode=@SiteCode;
 INSERT dbo.FVN_Warehouse(SiteCode,Name,IsActive,CreatedBy,AreaCode)
 SELECT @SiteCode,a.WhName,1,N'AREA_A0_SEED',a.AreaCode FROM @A0 a
 WHERE NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse w WHERE w.SiteCode=@SiteCode AND w.Name=a.WhName);
 INSERT dbo.FVN_Rack(SiteCode,WarehouseId,RackName,RackRowCount,ColumnCount,IsActive)
 SELECT @SiteCode,w.WarehouseId,N'RACK_AO',1,1,1 FROM dbo.FVN_Warehouse w JOIN @A0 a ON a.WhName=w.Name
 WHERE w.SiteCode=@SiteCode AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Rack r WHERE r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.RackName=N'RACK_AO');
 INSERT dbo.FVN_Slot(SiteCode,RackId,SlotNumber,IsOccupied,Capacity,Quantity,IsActive)
 SELECT @SiteCode,r.RackId,1,0,999999999,0,1 FROM dbo.FVN_Rack r JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
 JOIN @A0 a ON a.WhName=w.Name WHERE r.SiteCode=@SiteCode AND r.RackName=N'RACK_AO'
 AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot s WHERE s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.SlotNumber=1);
 UPDATE x SET AreaCode=a.AreaCode,IsActive=1
 FROM dbo.FVN_InventoryAreaSlot x JOIN dbo.FVN_Slot s ON s.SiteCode=x.SiteCode AND s.SlotId=x.SlotId
 JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
 JOIN @A0 a ON a.WhName=w.Name WHERE x.SiteCode=@SiteCode AND r.RackName=N'RACK_AO';
 INSERT dbo.FVN_InventoryAreaSlot(SiteCode,SlotId,AreaCode,IsActive,CreatedBy)
 SELECT @SiteCode,s.SlotId,a.AreaCode,1,N'AREA_A0_SEED'
 FROM dbo.FVN_Slot s JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
 JOIN @A0 a ON a.WhName=w.Name WHERE s.SiteCode=@SiteCode AND r.RackName=N'RACK_AO'
 AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot x WHERE x.SiteCode=s.SiteCode AND x.SlotId=s.SlotId);
END;
GO
/* Replace seed-only trigger with full Area + A0 seeding. */
IF OBJECT_ID(N'dbo.TR_FVN_PCTPSite_SeedAreas',N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_PCTPSite_SeedAreas;
GO
CREATE TRIGGER dbo.TR_FVN_PCTPSite_SeedAreas ON dbo.FVN_PCTPSite AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @SiteCode nvarchar(30);
 DECLARE site_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT SiteCode FROM inserted WHERE IsActive=1;
 OPEN site_cursor; FETCH NEXT FROM site_cursor INTO @SiteCode;
 WHILE @@FETCH_STATUS=0
 BEGIN
  EXEC MES.usp_FVN_Area_EnsureForSite @SiteCode=@SiteCode;
  EXEC MES.usp_FVN_Area_EnsureA0 @SiteCode=@SiteCode;
  FETCH NEXT FROM site_cursor INTO @SiteCode;
 END;
 CLOSE site_cursor; DEALLOCATE site_cursor;
END;
GO
DECLARE @SeedSite nvarchar(30);
DECLARE seed_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT SiteCode FROM dbo.FVN_PCTPSite WHERE IsActive=1;
OPEN seed_cursor; FETCH NEXT FROM seed_cursor INTO @SeedSite;
WHILE @@FETCH_STATUS=0
BEGIN
 EXEC MES.usp_FVN_Area_EnsureA0 @SiteCode=@SeedSite;
 FETCH NEXT FROM seed_cursor INTO @SeedSite;
END;
CLOSE seed_cursor; DEALLOCATE seed_cursor;
GO

/* Require AreaCode for newly created warehouses (migration 126 procedure, updated in-place). */
DECLARE @CreateProc nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Warehouse_Create'));
DECLARE @P1 nvarchar(200)=N'@Name             nvarchar(200),';
DECLARE @P2 nvarchar(300)=N'IF @IfsWarehouseCode IS NULL THROW 57903, N''Kho PCTP phải gắn một Kho IFS (chọn Kho IFS của Site).'', 1;';
DECLARE @P3 nvarchar(200)=N'INSERT dbo.FVN_Warehouse (SiteCode, Name, IsActive, CreatedBy, IfsWarehouseCode, IfsLocationNo)';
DECLARE @P4 nvarchar(200)=N'VALUES (@SiteCode, @Name, 1, @ActorCode, @IfsWarehouseCode, @LocationNo);';
IF @CreateProc IS NULL THROW 57944,N'MES.usp_FVN_Warehouse_Create missing.',1;
IF CHARINDEX(N'@AreaCode         varchar(8),',@CreateProc)=0
BEGIN
 IF CHARINDEX(@P1,@CreateProc)=0 OR CHARINDEX(@P3,@CreateProc)=0 OR CHARINDEX(@P4,@CreateProc)=0 OR CHARINDEX(@P2,@CreateProc)=0
  THROW 57944,N'MES.usp_FVN_Warehouse_Create differs from migration 126; cannot safely patch.',1;
 SET @CreateProc=REPLACE(@CreateProc,@P1,@P1+CHAR(10)+N'    @AreaCode         varchar(8),');
 SET @CreateProc=REPLACE(@CreateProc,@P2,
  N'IF @AreaCode NOT IN (''PART'',''WIP'',''FG'') THROW 57945, N''AreaCode phải là PART, WIP hoặc FG.'', 1;'+CHAR(10)+
  N'    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_Area WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode AND IsActive=1)'+CHAR(10)+
  N'        THROW 57946, N''AreaCode chưa được khai báo tại Site.'', 1;'+CHAR(10)+@P2);
 SET @CreateProc=REPLACE(@CreateProc,@P3,N'INSERT dbo.FVN_Warehouse (SiteCode, Name, IsActive, CreatedBy, AreaCode, IfsWarehouseCode, IfsLocationNo)');
 SET @CreateProc=REPLACE(@CreateProc,@P4,N'VALUES (@SiteCode, @Name, 1, @ActorCode, @AreaCode, @IfsWarehouseCode, @LocationNo);');
 DECLARE @CreateProcAt int=CHARINDEX(N'CREATE PROCEDURE',@CreateProc);
 IF @CreateProcAt=0 THROW 57948,N'Không tìm thấy CREATE PROCEDURE trong định nghĩa Warehouse_Create.',1;
 SET @CreateProc=STUFF(@CreateProc,@CreateProcAt,LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @CreateProc;
END;
GO

/* AREA is a SITE child scope in the central security policy. */
IF OBJECT_ID(N'SEC.RoleDataScope',N'U') IS NULL OR OBJECT_ID(N'SEC.UserDataScope',N'U') IS NULL THROW 57940,N'SEC scopes missing; run 037/038.',1;
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'SEC.RoleDataScope') AND name=N'CK_SEC_RDS_Type')
 OR NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'SEC.UserDataScope') AND name=N'CK_SEC_UDS_Type')
 THROW 57941,N'Expected security check constraints not found; stopped.',1;
ALTER TABLE SEC.RoleDataScope DROP CONSTRAINT CK_SEC_RDS_Type;
ALTER TABLE SEC.UserDataScope DROP CONSTRAINT CK_SEC_UDS_Type;
ALTER TABLE SEC.RoleDataScope ADD CONSTRAINT CK_SEC_RDS_Type CHECK(ScopeType IN('ALL','SITE','AREA','DEPARTMENT','WAREHOUSE','LINE','PROCESS','OWN'));
ALTER TABLE SEC.UserDataScope ADD CONSTRAINT CK_SEC_UDS_Type CHECK(ScopeType IN('ALL','SITE','AREA','DEPARTMENT','WAREHOUSE','LINE','PROCESS','OWN'));
GO
/* Patch 038 validation only; fail closed if the deployed source has changed. */
DECLARE @RP nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'SEC.usp_Admin_SaveRoleDataScope'));
DECLARE @UP nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'SEC.usp_Admin_SaveUserDataScope'));
DECLARE @Old nvarchar(200)=N'(''ALL'',''SITE'',''DEPARTMENT'',''WAREHOUSE'',''LINE'',''PROCESS'',''OWN'')';
DECLARE @New nvarchar(200)=N'(''ALL'',''SITE'',''AREA'',''DEPARTMENT'',''WAREHOUSE'',''LINE'',''PROCESS'',''OWN'')';
IF @RP IS NULL OR @UP IS NULL THROW 57943,N'SEC save-scope procedures missing.',1;
IF CHARINDEX(@New,@RP)=0
BEGIN
 IF CHARINDEX(@Old,@RP)=0 THROW 57943,N'SEC.usp_Admin_SaveRoleDataScope differs from 038; cannot patch.',1;
 SET @RP=REPLACE(@RP,@Old,@New);
 DECLARE @RoleProcAt int=CHARINDEX(N'CREATE PROCEDURE',@RP);
 IF @RoleProcAt=0 THROW 57949,N'Không tìm thấy CREATE PROCEDURE trong RoleDataScope.',1;
 SET @RP=STUFF(@RP,@RoleProcAt,LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @RP;
END;
IF CHARINDEX(@New,@UP)=0
BEGIN
 IF CHARINDEX(@Old,@UP)=0 THROW 57943,N'SEC.usp_Admin_SaveUserDataScope differs from 038; cannot patch.',1;
 SET @UP=REPLACE(@UP,@Old,@New);
 DECLARE @UserProcAt int=CHARINDEX(N'CREATE PROCEDURE',@UP);
 IF @UserProcAt=0 THROW 57950,N'Không tìm thấy CREATE PROCEDURE trong UserDataScope.',1;
 SET @UP=STUFF(@UP,@UserProcAt,LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @UP;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('127',N'Site-Area-Warehouse-Rack hierarchy, per-area A0, AREA scope');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127';
GO
