/*
128: Chuyển hàng nội bộ theo cấu trúc chuẩn SITE -> AREA -> WAREHOUSE (như lệnh chuyển kho TT của IFS).

Trước 128: dbo.PCTP_InternalLocation / PCTP_InternalStock / PCTP_InternalTransfer / PCTP_InternalReturn không có SiteCode / AreaCode;
           "vị trí nội bộ đích" là chuỗi tự do (LINE-A, QC-INTERNAL...) nên chuyển nội bộ nằm ngoài cấu trúc Site -> Area -> Kho.
Sau 128:   - Vị trí nội bộ = MỘT Kho chuẩn của Site (dbo.FVN_Warehouse, đã có AreaCode theo 127 và Kho IFS theo 126).
             PCTP_InternalLocation thêm SiteCode, AreaCode, WarehouseId (mỗi Kho tối đa một vị trí nội bộ / Site).
           - PCTP_InternalTransfer thêm SiteCode, AreaCode, SourceWarehouseId, DestWarehouseId.
             PCTP_InternalStock và PCTP_InternalReturn thêm SiteCode, AreaCode (Return thêm TargetWarehouseId).
           - Chỉ chuyển trong MỘT Site và MỘT Area; Kho đích phải đã gán Area, có Kho IFS và không phải Kho A0.
             Chuyển giữa các Area có chứng từ riêng (cấp phát / nhập thành phẩm), không đi qua chuyển nội bộ.
           - Vị trí nội bộ cũ (chuỗi tự do) KHÔNG bị đoán: chỉ tự gán khi tên trùng đúng MỘT Kho đang hoạt động của Site đã phát sinh chuyển;
             còn lại WarehouseId NULL, liệt kê ở MES.vw_FVN_InternalLocationAssignment (UNMAPPED) để gán tay bằng
             MES.usp_FVN_InternalLocation_MapToWarehouse. Vị trí chưa gán không nhận chuyển mới và không thu hồi được cho tới khi gán.

Thêm / đổi (không xoá bảng, không đổi số lượng tồn):
  - Cột SiteCode / AreaCode / (Source|Dest|Target)WarehouseId (NULL cho dữ liệu cũ) + CHECK ... WITH NOCHECK bắt buộc có giá trị cho dòng MỚI.
  - Bỏ UNIQUE theo LocationName toàn cục; thay bằng UNIQUE (SiteCode, WarehouseId) và UNIQUE LocationName chỉ cho vị trí chưa gán.
  - MES.usp_FVN_InternalLocation_EnsureForWarehouse, MES.usp_FVN_InternalLocation_MapToWarehouse, MES.vw_FVN_InternalLocationAssignment.

THỨ TỰ TRIỂN KHAI: chạy 128 TRƯỚC khi cài bản PCTP tương ứng; và gán Area cho mọi Kho (MES.vw_FVN_WarehouseAreaAssignment) trước khi dùng
bản PCTP này vì Kho chưa gán Area bị chặn cứng. Chạy lại được. SQL Server 2016.
Apply after 127 in FVN_PCTP:  sqlcmd -b -I -f 65001 -i 128_MES_InternalTransferSiteAreaWarehouse.sql
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 57960,N'Migration 128 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127') THROW 57961,N'Phải chạy 127 trước 128.',1;
IF OBJECT_ID(N'dbo.PCTP_InternalLocation',N'U') IS NULL OR OBJECT_ID(N'dbo.PCTP_InternalTransfer',N'U') IS NULL
 OR OBJECT_ID(N'dbo.PCTP_InternalStock',N'U') IS NULL OR OBJECT_ID(N'dbo.PCTP_InternalReturn',N'U') IS NULL
 THROW 57962,N'Thiếu bảng PCTP_InternalLocation / Transfer / Stock / Return (chạy PCTP_InternalTransfer.sql trước).',1;
IF OBJECT_ID(N'dbo.FVN_Area',N'U') IS NULL OR COL_LENGTH(N'dbo.FVN_Warehouse',N'AreaCode') IS NULL
 THROW 57962,N'Thiếu dbo.FVN_Area / FVN_Warehouse.AreaCode (migration 127).',1;
GO
/* 1) Cột mới (NULL cho dữ liệu cũ). */
IF COL_LENGTH(N'dbo.PCTP_InternalLocation',N'SiteCode') IS NULL ALTER TABLE dbo.PCTP_InternalLocation ADD SiteCode nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalLocation',N'AreaCode') IS NULL ALTER TABLE dbo.PCTP_InternalLocation ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalLocation',N'WarehouseId') IS NULL ALTER TABLE dbo.PCTP_InternalLocation ADD WarehouseId int NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalTransfer',N'SiteCode') IS NULL ALTER TABLE dbo.PCTP_InternalTransfer ADD SiteCode nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalTransfer',N'AreaCode') IS NULL ALTER TABLE dbo.PCTP_InternalTransfer ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalTransfer',N'SourceWarehouseId') IS NULL ALTER TABLE dbo.PCTP_InternalTransfer ADD SourceWarehouseId int NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalTransfer',N'DestWarehouseId') IS NULL ALTER TABLE dbo.PCTP_InternalTransfer ADD DestWarehouseId int NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalStock',N'SiteCode') IS NULL ALTER TABLE dbo.PCTP_InternalStock ADD SiteCode nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalStock',N'AreaCode') IS NULL ALTER TABLE dbo.PCTP_InternalStock ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalReturn',N'SiteCode') IS NULL ALTER TABLE dbo.PCTP_InternalReturn ADD SiteCode nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalReturn',N'AreaCode') IS NULL ALTER TABLE dbo.PCTP_InternalReturn ADD AreaCode varchar(8) NULL;
IF COL_LENGTH(N'dbo.PCTP_InternalReturn',N'TargetWarehouseId') IS NULL ALTER TABLE dbo.PCTP_InternalReturn ADD TargetWarehouseId int NULL;
GO
/* 2) Backfill chứng từ theo Slot nguồn: Site / Kho / Area lấy từ Kho (không đoán nếu Kho chưa gán Area). */
UPDATE t SET SiteCode=s.SiteCode, SourceWarehouseId=w.WarehouseId, AreaCode=w.AreaCode
FROM dbo.PCTP_InternalTransfer t
JOIN dbo.FVN_Slot s ON s.SlotId=t.SourceSlotId
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
WHERE t.SiteCode IS NULL;
GO
/* 3) Vị trí nội bộ cũ: chỉ tự gán khi MỌI lần chuyển đến vị trí đó cùng một Site và tên trùng đúng MỘT Kho hoạt động đã gán Area (không phải A0). */
;WITH ls AS(
 SELECT t.LocationId,MIN(t.SiteCode) SiteCode,COUNT(DISTINCT t.SiteCode) SiteCnt,SUM(CASE WHEN t.SiteCode IS NULL THEN 1 ELSE 0 END) NullCnt
 FROM dbo.PCTP_InternalTransfer t GROUP BY t.LocationId),
m AS(
 SELECT l.LocationId,w.SiteCode,w.WarehouseId,w.AreaCode,COUNT(*) OVER(PARTITION BY l.LocationId) Cnt
 FROM dbo.PCTP_InternalLocation l
 JOIN ls ON ls.LocationId=l.LocationId AND ls.SiteCnt=1 AND ls.NullCnt=0
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=ls.SiteCode AND w.IsActive=1 AND w.AreaCode IS NOT NULL
  AND w.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
  AND UPPER(LTRIM(RTRIM(w.Name))) COLLATE DATABASE_DEFAULT=UPPER(LTRIM(RTRIM(l.LocationName))) COLLATE DATABASE_DEFAULT
 WHERE l.WarehouseId IS NULL)
UPDATE l SET SiteCode=m.SiteCode,WarehouseId=m.WarehouseId,AreaCode=m.AreaCode
FROM dbo.PCTP_InternalLocation l JOIN m ON m.LocationId=l.LocationId
WHERE m.Cnt=1
  AND NOT EXISTS(SELECT 1 FROM dbo.PCTP_InternalLocation x WHERE x.SiteCode=m.SiteCode AND x.WarehouseId=m.WarehouseId AND x.LocationId<>l.LocationId);
GO
UPDATE t SET DestWarehouseId=l.WarehouseId
FROM dbo.PCTP_InternalTransfer t JOIN dbo.PCTP_InternalLocation l ON l.LocationId=t.LocationId
WHERE t.DestWarehouseId IS NULL AND l.WarehouseId IS NOT NULL;
UPDATE s SET SiteCode=l.SiteCode,AreaCode=l.AreaCode
FROM dbo.PCTP_InternalStock s JOIN dbo.PCTP_InternalLocation l ON l.LocationId=s.LocationId
WHERE s.SiteCode IS NULL AND l.WarehouseId IS NOT NULL;
UPDATE r SET SiteCode=s.SiteCode,AreaCode=w.AreaCode,TargetWarehouseId=w.WarehouseId
FROM dbo.PCTP_InternalReturn r
JOIN dbo.FVN_Slot s ON s.SlotId=r.TargetSlotId
JOIN dbo.FVN_Rack rk ON rk.SiteCode=s.SiteCode AND rk.RackId=s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
WHERE r.SiteCode IS NULL;
GO
/* 4) Unique: Kho chuẩn <-> một vị trí nội bộ / Site; tên tự do chỉ unique cho vị trí chưa gán. */
DECLARE @uq sysname=(SELECT kc.name FROM sys.key_constraints kc WHERE kc.parent_object_id=OBJECT_ID(N'dbo.PCTP_InternalLocation') AND kc.name=N'UQ_PCTP_InternalLocation_Name');
IF @uq IS NOT NULL EXEC(N'ALTER TABLE dbo.PCTP_InternalLocation DROP CONSTRAINT '+N'[UQ_PCTP_InternalLocation_Name]');
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.PCTP_InternalLocation') AND name=N'UX_PCTP_InternalLocation_SiteWarehouse')
 CREATE UNIQUE INDEX UX_PCTP_InternalLocation_SiteWarehouse ON dbo.PCTP_InternalLocation(SiteCode,WarehouseId) WHERE WarehouseId IS NOT NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.PCTP_InternalLocation') AND name=N'UX_PCTP_InternalLocation_LegacyName')
 CREATE UNIQUE INDEX UX_PCTP_InternalLocation_LegacyName ON dbo.PCTP_InternalLocation(LocationName) WHERE WarehouseId IS NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.PCTP_InternalStock') AND name=N'IX_PCTP_InternalStock_SiteArea')
 CREATE INDEX IX_PCTP_InternalStock_SiteArea ON dbo.PCTP_InternalStock(SiteCode,AreaCode,LocationId);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.PCTP_InternalTransfer') AND name=N'IX_PCTP_InternalTransfer_SiteArea')
 CREATE INDEX IX_PCTP_InternalTransfer_SiteArea ON dbo.PCTP_InternalTransfer(SiteCode,AreaCode,CreatedAt DESC);
GO
/* 5) FK về Area / Kho + CHECK bắt buộc cho dòng mới (WITH NOCHECK: dữ liệu cũ chưa gán không bị từ chối khi cập nhật số lượng). */
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_PCTP_InternalLocation_Area')
 ALTER TABLE dbo.PCTP_InternalLocation WITH CHECK ADD CONSTRAINT FK_PCTP_InternalLocation_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_PCTP_InternalTransfer_Area')
 ALTER TABLE dbo.PCTP_InternalTransfer WITH CHECK ADD CONSTRAINT FK_PCTP_InternalTransfer_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_PCTP_InternalStock_Area')
 ALTER TABLE dbo.PCTP_InternalStock WITH CHECK ADD CONSTRAINT FK_PCTP_InternalStock_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_PCTP_InternalReturn_Area')
 ALTER TABLE dbo.PCTP_InternalReturn WITH CHECK ADD CONSTRAINT FK_PCTP_InternalReturn_Area FOREIGN KEY(SiteCode,AreaCode) REFERENCES dbo.FVN_Area(SiteCode,AreaCode);
/* FK về Kho chỉ tạo được khi FVN_Warehouse có khoá duy nhất (SiteCode, WarehouseId); nếu không, proc bên dưới vẫn kiểm tra. */
IF EXISTS(SELECT 1 FROM sys.indexes i WHERE i.object_id=OBJECT_ID(N'dbo.FVN_Warehouse') AND (i.is_unique=1 OR i.is_primary_key=1) AND i.has_filter=0
   AND (SELECT COUNT(*) FROM sys.index_columns ic WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0)=2
   AND (SELECT COUNT(*) FROM sys.index_columns ic JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
        WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0 AND c.name IN(N'SiteCode',N'WarehouseId'))=2)
 AND NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_PCTP_InternalLocation_Warehouse')
 ALTER TABLE dbo.PCTP_InternalLocation WITH CHECK ADD CONSTRAINT FK_PCTP_InternalLocation_Warehouse FOREIGN KEY(SiteCode,WarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId);
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_PCTP_InternalTransfer_SiteArea')
 ALTER TABLE dbo.PCTP_InternalTransfer WITH NOCHECK ADD CONSTRAINT CK_PCTP_InternalTransfer_SiteArea
 CHECK(SiteCode IS NOT NULL AND AreaCode IS NOT NULL AND SourceWarehouseId IS NOT NULL AND DestWarehouseId IS NOT NULL);
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_PCTP_InternalStock_SiteArea')
 ALTER TABLE dbo.PCTP_InternalStock WITH NOCHECK ADD CONSTRAINT CK_PCTP_InternalStock_SiteArea CHECK(SiteCode IS NOT NULL AND AreaCode IS NOT NULL);
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_PCTP_InternalReturn_SiteArea')
 ALTER TABLE dbo.PCTP_InternalReturn WITH NOCHECK ADD CONSTRAINT CK_PCTP_InternalReturn_SiteArea CHECK(SiteCode IS NOT NULL AND AreaCode IS NOT NULL AND TargetWarehouseId IS NOT NULL);
GO
/* 6) Lấy (hoặc tạo) vị trí nội bộ của một Kho chuẩn làm Kho đích. Chạy trong transaction của người gọi. */
IF OBJECT_ID(N'MES.usp_FVN_InternalLocation_EnsureForWarehouse',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_InternalLocation_EnsureForWarehouse AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_InternalLocation_EnsureForWarehouse
 @SiteCode nvarchar(30),@WarehouseId int,@SourceAreaCode varchar(8),@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @SourceAreaCode=UPPER(LTRIM(RTRIM(ISNULL(@SourceAreaCode,''))));
 DECLARE @Name nvarchar(200),@Area varchar(8),@Ifs nvarchar(100),@Active bit,@LocationId int;
 SELECT @Name=w.Name,@Area=w.AreaCode,@Ifs=CONVERT(nvarchar(100),w.IfsWarehouseCode),@Active=w.IsActive
 FROM dbo.FVN_Warehouse w WHERE w.SiteCode=@SiteCode AND w.WarehouseId=@WarehouseId;
 IF @Name IS NULL OR @Active=0 THROW 57970,N'Kho đích không tồn tại / không hoạt động tại Site.',1;
 IF @Area IS NULL THROW 57971,N'Kho đích chưa gán khu vực (AreaCode). Gán bằng MES.usp_FVN_Warehouse_SetAreaCode (xem MES.vw_FVN_WarehouseAreaAssignment).',1;
 IF @Name IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP') THROW 57972,N'Kho A0 không phải Kho đích chuyển nội bộ.',1;
 IF NULLIF(LTRIM(RTRIM(@Ifs)),N'') IS NULL THROW 57973,N'Kho đích chưa gắn Kho IFS; chuyển nội bộ chỉ giữa các Kho chuẩn đã map IFS.',1;
 IF @SourceAreaCode<>'' AND @Area<>@SourceAreaCode THROW 57974,N'Chuyển nội bộ chỉ trong cùng một khu vực; giữa các khu vực dùng chứng từ cấp phát / nhập thành phẩm.',1;

 SELECT @LocationId=LocationId FROM dbo.PCTP_InternalLocation WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId;
 IF @LocationId IS NULL
 BEGIN
  /* Nhận lại vị trí cũ cùng tên chưa gán nếu mọi lần chuyển trước đó thuộc đúng Site này (giữ nguyên tồn nội bộ cũ). */
  SELECT TOP(1) @LocationId=l.LocationId FROM dbo.PCTP_InternalLocation l WITH(UPDLOCK,HOLDLOCK)
  WHERE l.WarehouseId IS NULL AND UPPER(LTRIM(RTRIM(l.LocationName))) COLLATE DATABASE_DEFAULT=UPPER(LTRIM(RTRIM(@Name))) COLLATE DATABASE_DEFAULT
    AND NOT EXISTS(SELECT 1 FROM dbo.PCTP_InternalTransfer t WHERE t.LocationId=l.LocationId AND (t.SiteCode IS NULL OR t.SiteCode<>@SiteCode));
  IF @LocationId IS NOT NULL
   UPDATE dbo.PCTP_InternalLocation SET SiteCode=@SiteCode,AreaCode=@Area,WarehouseId=@WarehouseId,IsActive=1 WHERE LocationId=@LocationId;
  ELSE
  BEGIN
   INSERT dbo.PCTP_InternalLocation(LocationName,IsActive,SiteCode,AreaCode,WarehouseId) VALUES(@Name,1,@SiteCode,@Area,@WarehouseId);
   SET @LocationId=CONVERT(int,SCOPE_IDENTITY());
  END;
  UPDATE dbo.PCTP_InternalStock SET SiteCode=@SiteCode,AreaCode=@Area WHERE LocationId=@LocationId AND SiteCode IS NULL;
  UPDATE dbo.PCTP_InternalTransfer SET SiteCode=@SiteCode,DestWarehouseId=@WarehouseId WHERE LocationId=@LocationId AND DestWarehouseId IS NULL;
 END
 ELSE UPDATE dbo.PCTP_InternalLocation SET IsActive=1,AreaCode=@Area WHERE LocationId=@LocationId AND (IsActive=0 OR AreaCode IS NULL OR AreaCode<>@Area);
 SELECT @LocationId AS LocationId;
END;
GO
/* 7) Gán tay vị trí nội bộ cũ (chuỗi tự do) vào một Kho chuẩn. */
IF OBJECT_ID(N'MES.usp_FVN_InternalLocation_MapToWarehouse',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_InternalLocation_MapToWarehouse AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_InternalLocation_MapToWarehouse
 @LocationId int,@SiteCode nvarchar(30),@WarehouseId int,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 DECLARE @Area varchar(8),@Name nvarchar(200),@Ifs nvarchar(100),@Active bit;
 IF NOT EXISTS(SELECT 1 FROM dbo.PCTP_InternalLocation WHERE LocationId=@LocationId) THROW 57975,N'Vị trí nội bộ không tồn tại.',1;
 IF EXISTS(SELECT 1 FROM dbo.PCTP_InternalLocation WHERE LocationId=@LocationId AND WarehouseId IS NOT NULL) THROW 57976,N'Vị trí nội bộ đã gán Kho.',1;
 SELECT @Name=w.Name,@Area=w.AreaCode,@Ifs=CONVERT(nvarchar(100),w.IfsWarehouseCode),@Active=w.IsActive FROM dbo.FVN_Warehouse w WHERE w.SiteCode=@SiteCode AND w.WarehouseId=@WarehouseId;
 IF @Name IS NULL OR @Active=0 THROW 57970,N'Kho không tồn tại / không hoạt động tại Site.',1;
 IF @Area IS NULL THROW 57971,N'Kho chưa gán khu vực (AreaCode).',1;
 IF @Name IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP') THROW 57972,N'Không gán vị trí nội bộ vào Kho A0.',1;
 IF NULLIF(LTRIM(RTRIM(@Ifs)),N'') IS NULL THROW 57973,N'Kho chưa gắn Kho IFS.',1;
 IF EXISTS(SELECT 1 FROM dbo.PCTP_InternalLocation WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId) THROW 57977,N'Kho này đã có vị trí nội bộ; không gộp tự động.',1;
 IF EXISTS(SELECT 1 FROM dbo.PCTP_InternalTransfer t WHERE t.LocationId=@LocationId AND (t.SiteCode IS NULL OR t.SiteCode<>@SiteCode OR t.AreaCode IS NULL OR t.AreaCode<>@Area))
  THROW 57978,N'Có lần chuyển đến vị trí này từ Site / khu vực khác Kho được chọn.',1;
 UPDATE dbo.PCTP_InternalLocation SET SiteCode=@SiteCode,AreaCode=@Area,WarehouseId=@WarehouseId,IsActive=1 WHERE LocationId=@LocationId;
 UPDATE dbo.PCTP_InternalStock SET SiteCode=@SiteCode,AreaCode=@Area WHERE LocationId=@LocationId;
 UPDATE dbo.PCTP_InternalTransfer SET DestWarehouseId=@WarehouseId WHERE LocationId=@LocationId AND DestWarehouseId IS NULL;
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
FROM dbo.PCTP_InternalLocation l
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=l.SiteCode AND w.WarehouseId=l.WarehouseId
OUTER APPLY(SELECT SUM(s.Quantity) Quantity FROM dbo.PCTP_InternalStock s WHERE s.LocationId=l.LocationId) st;
GO
/* 8) Cảnh báo cấu hình còn thiếu (không dừng migration; mã PCTP chặn cứng Kho chưa gán Area). */
DECLARE @U int=(SELECT COUNT(*) FROM MES.vw_FVN_WarehouseAreaAssignment WHERE AssignmentStatus='UNASSIGNED');
DECLARE @L int=(SELECT COUNT(*) FROM MES.vw_FVN_InternalLocationAssignment WHERE AssignmentStatus<>'OK');
IF @U>0 RAISERROR(N'Còn %d Kho chưa gán Area: gán bằng MES.usp_FVN_Warehouse_SetAreaCode (hoặc form Map Kho PCTP - Kho IFS) trước khi vận hành; Kho đó bị chặn di chuyển / chuyển nội bộ.',10,1,@U) WITH NOWAIT;
IF @L>0 RAISERROR(N'Còn %d vị trí nội bộ chưa chuẩn: xem MES.vw_FVN_InternalLocationAssignment, gán bằng MES.usp_FVN_InternalLocation_MapToWarehouse.',10,1,@L) WITH NOWAIT;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='128')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('128',N'Internal transfer follows Site-Area-Warehouse');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='128';
GO
