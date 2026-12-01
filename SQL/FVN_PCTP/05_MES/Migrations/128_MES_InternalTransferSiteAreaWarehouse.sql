/*
128: Chuyển hàng nội bộ theo cấu trúc chuẩn SITE -> AREA -> WAREHOUSE (như lệnh chuyển kho TT của IFS), trên bảng FVN_PCTP.

Trong FVN_PCTP các bảng chuyển nội bộ là dbo.FVN_InternalLocation / FVN_InternalTransfer / FVN_InternalReturn (migration 017, đã có SiteCode).
Các bảng dbo.PCTP_Internal* chỉ là bản CŨ (LegacyCandidates), KHÔNG tồn tại trong FVN_PCTP và migration này không còn dùng chúng.
Tồn nội bộ KHÔNG lưu ở bảng thứ hai (migration 017): lấy từ MES.FVN_InventoryBalance tại Location IFS (MESLocationNo) của vị trí nội bộ.

Sau 128:
  - Vị trí nội bộ = MỘT Kho chuẩn của Site (dbo.FVN_Warehouse, AreaCode theo 127, Kho IFS theo 126). FVN_InternalLocation thêm AreaCode,
    WarehouseId (mỗi Kho tối đa một vị trí nội bộ / Site); MESLocationNo của vị trí lấy từ FVN_Warehouse.IfsLocationNo.
  - FVN_InternalTransfer thêm AreaCode, SourceWarehouseId, DestWarehouseId; FVN_InternalReturn thêm AreaCode, TargetWarehouseId.
  - Chỉ chuyển trong MỘT Site và MỘT Area; Kho đích phải đã gán Area, có Kho IFS + Location IFS hợp lệ và không phải Kho A0.
  - Vị trí nội bộ cũ KHÔNG bị đoán: chỉ tự gán khi MESLocationNo trùng đúng MỘT Kho hoạt động đã gán Area của cùng Site;
    còn lại WarehouseId NULL, liệt kê ở MES.vw_FVN_InternalLocationAssignment (UNMAPPED) để gán tay bằng MES.usp_FVN_InternalLocation_MapToWarehouse.
Không xoá bảng, không đổi số lượng tồn. CHECK ... WITH NOCHECK bắt buộc Area / Kho cho dòng MỚI. Chạy lại được. SQL Server 2016.
THỨ TỰ: chạy 128 TRƯỚC khi cài bản PCTP tương ứng; gán Area cho mọi Kho (MES.vw_FVN_WarehouseAreaAssignment) trước khi vận hành.
Apply after 127 in FVN_PCTP:  sqlcmd -b -I -f 65001 -i 128_MES_InternalTransferSiteAreaWarehouse.sql
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
BEGIN RAISERROR(N'Migration 128 chỉ chạy trong FVN_PCTP. Không có gì được thay đổi.',16,1); SET NOEXEC ON; END
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127')
BEGIN RAISERROR(N'Phải chạy 127 trước 128. Không có gì được thay đổi.',16,1); SET NOEXEC ON; END
GO
IF OBJECT_ID(N'dbo.FVN_InternalLocation',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_InternalTransfer',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_InternalReturn',N'U') IS NULL
BEGIN RAISERROR(N'Thiếu dbo.FVN_InternalLocation / FVN_InternalTransfer / FVN_InternalReturn (migration 017). Không có gì được thay đổi.',16,1); SET NOEXEC ON; END
GO
IF OBJECT_ID(N'dbo.FVN_Area',N'U') IS NULL OR COL_LENGTH(N'dbo.FVN_Warehouse',N'AreaCode') IS NULL OR COL_LENGTH(N'dbo.FVN_Warehouse',N'IfsLocationNo') IS NULL
BEGIN RAISERROR(N'Thiếu dbo.FVN_Area / FVN_Warehouse.AreaCode (127) hoặc FVN_Warehouse.IfsLocationNo (086). Không có gì được thay đổi.',16,1); SET NOEXEC ON; END
GO
/* 1) Cột mới (NULL cho dữ liệu cũ). */
IF COL_LENGTH(N'dbo.FVN_InternalLocation',N'AreaCode') IS NULL ALTER TABLE dbo.FVN_InternalLocation ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.FVN_InternalLocation',N'WarehouseId') IS NULL ALTER TABLE dbo.FVN_InternalLocation ADD WarehouseId int NULL;
IF COL_LENGTH(N'dbo.FVN_InternalTransfer',N'AreaCode') IS NULL ALTER TABLE dbo.FVN_InternalTransfer ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.FVN_InternalTransfer',N'SourceWarehouseId') IS NULL ALTER TABLE dbo.FVN_InternalTransfer ADD SourceWarehouseId int NULL;
IF COL_LENGTH(N'dbo.FVN_InternalTransfer',N'DestWarehouseId') IS NULL ALTER TABLE dbo.FVN_InternalTransfer ADD DestWarehouseId int NULL;
IF COL_LENGTH(N'dbo.FVN_InternalReturn',N'AreaCode') IS NULL ALTER TABLE dbo.FVN_InternalReturn ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.FVN_InternalReturn',N'TargetWarehouseId') IS NULL ALTER TABLE dbo.FVN_InternalReturn ADD TargetWarehouseId int NULL;
GO
/* 2) Backfill chứng từ theo Slot nguồn (Area lấy từ Kho; không đoán nếu Kho chưa gán Area). */
UPDATE t SET AreaCode=w.AreaCode, SourceWarehouseId=w.WarehouseId
FROM dbo.FVN_InternalTransfer t
JOIN dbo.FVN_Slot s ON s.SiteCode=t.SiteCode AND s.SlotId=t.SourceSlotId
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
WHERE w.AreaCode IS NOT NULL AND (t.AreaCode IS NULL OR t.SourceWarehouseId IS NULL);
GO
/* Vị trí nội bộ cũ: chỉ tự gán khi Location IFS (MESLocationNo) trùng đúng MỘT Kho hoạt động đã gán Area (không phải A0) của cùng Site. */
;WITH c AS(
 SELECT l.LocationId,w.WarehouseId,w.AreaCode,COUNT(*) OVER(PARTITION BY l.LocationId) Cnt
 FROM dbo.FVN_InternalLocation l
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=l.SiteCode AND w.IsActive=1 AND w.AreaCode IS NOT NULL
  AND w.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
  AND CONVERT(nvarchar(100),w.IfsLocationNo) COLLATE DATABASE_DEFAULT = l.MESLocationNo COLLATE DATABASE_DEFAULT
 WHERE l.WarehouseId IS NULL)
UPDATE l SET AreaCode=c.AreaCode,WarehouseId=c.WarehouseId
FROM dbo.FVN_InternalLocation l JOIN c ON c.LocationId=l.LocationId
WHERE c.Cnt=1
  AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InternalLocation x WHERE x.SiteCode=l.SiteCode AND x.WarehouseId=c.WarehouseId AND x.LocationId<>l.LocationId);
GO
UPDATE t SET DestWarehouseId=l.WarehouseId
FROM dbo.FVN_InternalTransfer t JOIN dbo.FVN_InternalLocation l ON l.SiteCode=t.SiteCode AND l.LocationId=t.LocationId
WHERE t.DestWarehouseId IS NULL AND l.WarehouseId IS NOT NULL;
UPDATE r SET AreaCode=w.AreaCode,TargetWarehouseId=w.WarehouseId
FROM dbo.FVN_InternalReturn r
JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.SlotId=r.TargetSlotId
JOIN dbo.FVN_Rack rk ON rk.SiteCode=s.SiteCode AND rk.RackId=s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
WHERE w.AreaCode IS NOT NULL AND (r.AreaCode IS NULL OR r.TargetWarehouseId IS NULL);
GO
/* 3) Mỗi Kho chuẩn <-> một vị trí nội bộ / Site; chỉ mục theo Site/Area. */
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_InternalLocation') AND name=N'UX_FVN_InternalLocation_SiteWarehouse')
 CREATE UNIQUE INDEX UX_FVN_InternalLocation_SiteWarehouse ON dbo.FVN_InternalLocation(SiteCode,WarehouseId) WHERE WarehouseId IS NOT NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_InternalTransfer') AND name=N'IX_FVN_InternalTransfer_SiteArea')
 CREATE INDEX IX_FVN_InternalTransfer_SiteArea ON dbo.FVN_InternalTransfer(SiteCode,AreaCode,CreatedAt DESC);
GO
/* 4) FK về Area / Kho + CHECK bắt buộc cho dòng mới (WITH NOCHECK: dữ liệu cũ chưa gán không bị từ chối khi cập nhật). */
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalLocation_Area')
 ALTER TABLE dbo.FVN_InternalLocation WITH CHECK ADD CONSTRAINT FK_FVN_InternalLocation_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalLocation_Warehouse')
 ALTER TABLE dbo.FVN_InternalLocation WITH CHECK ADD CONSTRAINT FK_FVN_InternalLocation_Warehouse FOREIGN KEY(SiteCode,WarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalTransfer_Area')
 ALTER TABLE dbo.FVN_InternalTransfer WITH CHECK ADD CONSTRAINT FK_FVN_InternalTransfer_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalTransfer_SourceWarehouse')
 ALTER TABLE dbo.FVN_InternalTransfer WITH CHECK ADD CONSTRAINT FK_FVN_InternalTransfer_SourceWarehouse FOREIGN KEY(SiteCode,SourceWarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalTransfer_DestWarehouse')
 ALTER TABLE dbo.FVN_InternalTransfer WITH CHECK ADD CONSTRAINT FK_FVN_InternalTransfer_DestWarehouse FOREIGN KEY(SiteCode,DestWarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalReturn_Area')
 ALTER TABLE dbo.FVN_InternalReturn WITH CHECK ADD CONSTRAINT FK_FVN_InternalReturn_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_InternalReturn_TargetWarehouse')
 ALTER TABLE dbo.FVN_InternalReturn WITH CHECK ADD CONSTRAINT FK_FVN_InternalReturn_TargetWarehouse FOREIGN KEY(SiteCode,TargetWarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId);
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_InternalTransfer_SiteArea')
 ALTER TABLE dbo.FVN_InternalTransfer WITH NOCHECK ADD CONSTRAINT CK_FVN_InternalTransfer_SiteArea
 CHECK(AreaCode IS NOT NULL AND SourceWarehouseId IS NOT NULL AND DestWarehouseId IS NOT NULL);
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_InternalReturn_SiteArea')
 ALTER TABLE dbo.FVN_InternalReturn WITH NOCHECK ADD CONSTRAINT CK_FVN_InternalReturn_SiteArea
 CHECK(AreaCode IS NOT NULL AND TargetWarehouseId IS NOT NULL);
GO
/* 5) Lấy (hoặc tạo) vị trí nội bộ của một Kho chuẩn làm Kho đích. Chạy trong transaction của người gọi. */
IF OBJECT_ID(N'MES.usp_FVN_InternalLocation_EnsureForWarehouse',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_InternalLocation_EnsureForWarehouse AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_InternalLocation_EnsureForWarehouse
 @SiteCode nvarchar(30),@WarehouseId int,@SourceAreaCode varchar(8),@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @SourceAreaCode=UPPER(LTRIM(RTRIM(ISNULL(@SourceAreaCode,''))));
 DECLARE @Name nvarchar(200),@Area varchar(8),@Ifs nvarchar(100),@IfsLoc nvarchar(100),@Active bit,@LocationId int,@Code nvarchar(60);
 SELECT @Name=w.Name,@Area=w.AreaCode,@Ifs=CONVERT(nvarchar(100),w.IfsWarehouseCode),@IfsLoc=CONVERT(nvarchar(100),w.IfsLocationNo),@Active=w.IsActive
 FROM dbo.FVN_Warehouse w WHERE w.SiteCode=@SiteCode AND w.WarehouseId=@WarehouseId;
 IF @Name IS NULL OR @Active=0 THROW 57970,N'Kho đích không tồn tại / không hoạt động tại Site.',1;
 IF @Area IS NULL THROW 57971,N'Kho đích chưa gán khu vực (AreaCode). Gán bằng MES.usp_FVN_Warehouse_SetAreaCode (xem MES.vw_FVN_WarehouseAreaAssignment).',1;
 IF @Name IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP') THROW 57972,N'Kho A0 không phải Kho đích chuyển nội bộ.',1;
 IF NULLIF(LTRIM(RTRIM(@Ifs)),N'') IS NULL THROW 57973,N'Kho đích chưa gắn Kho IFS; chuyển nội bộ chỉ giữa các Kho chuẩn đã map IFS.',1;
 IF @SourceAreaCode<>'' AND @Area<>@SourceAreaCode THROW 57974,N'Chuyển nội bộ chỉ trong cùng một khu vực; giữa các khu vực dùng chứng từ cấp phát / nhập thành phẩm.',1;
 IF NULLIF(LTRIM(RTRIM(@IfsLoc)),N'') IS NULL
    OR NOT EXISTS(SELECT 1 FROM MES.FVN_IfsInventoryLocation WHERE SiteCode=@SiteCode AND LocationNo=@IfsLoc)
  THROW 57979,N'Kho đích chưa có Location IFS hợp lệ (FVN_Warehouse.IfsLocationNo); gán Location IFS cho Kho trước khi chuyển nội bộ.',1;

 SELECT @LocationId=LocationId FROM dbo.FVN_InternalLocation WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId;
 IF @LocationId IS NULL
 BEGIN
  /* Nhận lại vị trí cũ chưa gán có cùng Location IFS và mọi lần chuyển trước đó cùng Site (giữ nguyên lịch sử). */
  SELECT TOP(1) @LocationId=l.LocationId FROM dbo.FVN_InternalLocation l WITH(UPDLOCK,HOLDLOCK)
  WHERE l.SiteCode=@SiteCode AND l.WarehouseId IS NULL AND l.MESLocationNo=@IfsLoc;
  IF @LocationId IS NOT NULL
   UPDATE dbo.FVN_InternalLocation SET AreaCode=@Area,WarehouseId=@WarehouseId,IsActive=1 WHERE LocationId=@LocationId;
  ELSE
  BEGIN
   SET @Code=N'WH'+RIGHT(N'000000'+CONVERT(nvarchar(20),@WarehouseId),6);
   INSERT dbo.FVN_InternalLocation(SiteCode,LocationCode,LocationName,MESLocationNo,IsActive,AreaCode,WarehouseId)
   VALUES(@SiteCode,@Code,@Name,@IfsLoc,1,@Area,@WarehouseId);
   SET @LocationId=CONVERT(int,SCOPE_IDENTITY());
  END;
  UPDATE dbo.FVN_InternalTransfer SET DestWarehouseId=@WarehouseId WHERE SiteCode=@SiteCode AND LocationId=@LocationId AND DestWarehouseId IS NULL;
 END
 ELSE UPDATE dbo.FVN_InternalLocation SET IsActive=1,AreaCode=@Area WHERE LocationId=@LocationId AND (IsActive=0 OR AreaCode IS NULL OR AreaCode<>@Area);
 SELECT @LocationId AS LocationId;
END;
GO
/* 6) Gán tay vị trí nội bộ cũ vào một Kho chuẩn. */
IF OBJECT_ID(N'MES.usp_FVN_InternalLocation_MapToWarehouse',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_InternalLocation_MapToWarehouse AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_InternalLocation_MapToWarehouse
 @LocationId int,@SiteCode nvarchar(30),@WarehouseId int,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 DECLARE @Area varchar(8),@Name nvarchar(200),@Ifs nvarchar(100),@Active bit;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InternalLocation WHERE LocationId=@LocationId AND SiteCode=@SiteCode) THROW 57975,N'Vị trí nội bộ không tồn tại tại Site.',1;
 IF EXISTS(SELECT 1 FROM dbo.FVN_InternalLocation WHERE LocationId=@LocationId AND WarehouseId IS NOT NULL) THROW 57976,N'Vị trí nội bộ đã gán Kho.',1;
 SELECT @Name=w.Name,@Area=w.AreaCode,@Ifs=CONVERT(nvarchar(100),w.IfsWarehouseCode),@Active=w.IsActive FROM dbo.FVN_Warehouse w WHERE w.SiteCode=@SiteCode AND w.WarehouseId=@WarehouseId;
 IF @Name IS NULL OR @Active=0 THROW 57970,N'Kho không tồn tại / không hoạt động tại Site.',1;
 IF @Area IS NULL THROW 57971,N'Kho chưa gán khu vực (AreaCode).',1;
 IF @Name IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP') THROW 57972,N'Không gán vị trí nội bộ vào Kho A0.',1;
 IF NULLIF(LTRIM(RTRIM(@Ifs)),N'') IS NULL THROW 57973,N'Kho chưa gắn Kho IFS.',1;
 IF EXISTS(SELECT 1 FROM dbo.FVN_InternalLocation WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId) THROW 57977,N'Kho này đã có vị trí nội bộ; không gộp tự động.',1;
 IF EXISTS(SELECT 1 FROM dbo.FVN_InternalTransfer t WHERE t.SiteCode=@SiteCode AND t.LocationId=@LocationId AND (t.AreaCode IS NULL OR t.AreaCode<>@Area))
  THROW 57978,N'Có lần chuyển đến vị trí này từ khu vực khác Kho được chọn (hoặc chưa có khu vực).',1;
 UPDATE dbo.FVN_InternalLocation SET AreaCode=@Area,WarehouseId=@WarehouseId,IsActive=1 WHERE SiteCode=@SiteCode AND LocationId=@LocationId;
 UPDATE dbo.FVN_InternalTransfer SET DestWarehouseId=@WarehouseId WHERE SiteCode=@SiteCode AND LocationId=@LocationId AND DestWarehouseId IS NULL;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_InternalLocationAssignment',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_InternalLocationAssignment AS SELECT 1 X;');
GO
ALTER VIEW MES.vw_FVN_InternalLocationAssignment AS
SELECT l.LocationId,l.LocationName,l.SiteCode,l.AreaCode,l.WarehouseId,w.Name WarehouseName,w.AreaCode WarehouseAreaCode,
 ISNULL(st.Quantity,0) InternalQuantity,
 CASE WHEN l.WarehouseId IS NULL THEN 'UNMAPPED' WHEN w.WarehouseId IS NULL OR w.IsActive=0 THEN 'WAREHOUSE_MISSING'
      WHEN w.AreaCode IS NULL THEN 'WAREHOUSE_UNASSIGNED_AREA' WHEN w.AreaCode<>l.AreaCode THEN 'AREA_MISMATCH'
      WHEN NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),w.IfsWarehouseCode))),N'') IS NULL THEN 'WAREHOUSE_NO_IFS' ELSE 'OK' END AssignmentStatus
FROM dbo.FVN_InternalLocation l
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=l.SiteCode AND w.WarehouseId=l.WarehouseId
OUTER APPLY(SELECT SUM(b.OnHandQty) Quantity FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=l.SiteCode AND b.LocationNo=l.MESLocationNo) st;
GO
/* 7) Cảnh báo cấu hình còn thiếu (không dừng migration; mã PCTP chặn cứng Kho chưa gán Area). */
DECLARE @U int=(SELECT COUNT(*) FROM MES.vw_FVN_WarehouseAreaAssignment WHERE AssignmentStatus='UNASSIGNED');
DECLARE @L int=(SELECT COUNT(*) FROM MES.vw_FVN_InternalLocationAssignment WHERE AssignmentStatus<>'OK');
IF @U>0 RAISERROR(N'Còn %d Kho chưa gán Area: gán bằng MES.usp_FVN_Warehouse_SetAreaCode (hoặc form Map Kho PCTP - Kho IFS) trước khi vận hành; Kho đó bị chặn di chuyển / chuyển nội bộ.',10,1,@U) WITH NOWAIT;
IF @L>0 RAISERROR(N'Còn %d vị trí nội bộ chưa chuẩn: xem MES.vw_FVN_InternalLocationAssignment, gán bằng MES.usp_FVN_InternalLocation_MapToWarehouse.',10,1,@L) WITH NOWAIT;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='128')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('128',N'Internal transfer follows Site-Area-Warehouse (FVN_Internal* tables)');
GO
SET NOEXEC OFF;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='128';
GO
