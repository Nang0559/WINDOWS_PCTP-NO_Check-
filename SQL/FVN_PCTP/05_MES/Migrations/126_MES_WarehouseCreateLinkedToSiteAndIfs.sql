/*
 Migration 126: tạo Kho PCTP (dbo.FVN_Warehouse) LUÔN gắn Site + Kho IFS (+ Location IFS), không còn tạo Kho "trôi" chỉ có tên.

   MES.usp_FVN_Warehouse_Create : một transaction duy nhất
       - Site phải có trong dbo.FVN_PCTPSite và đang hoạt động
       - Kho IFS (MES.FVN_IfsWarehouse) bắt buộc, đang hoạt động, chưa map cho Kho PCTP khác của Site
       - Location IFS tùy chọn; nếu có phải thuộc đúng Kho IFS đó, đang hoạt động, chưa Kho PCTP nào khác dùng (cùng luật 096)
       - Tên Kho không trùng trong Site (Kho đang hoạt động)
     Trả về 1 dòng: SiteCode, WarehouseId, Name, IfsWarehouseCode, IfsLocationNo.

 Không đổi bảng. Chạy sau 125 trong FVN_PCTP. Chạy lại được.
 Rollback: DROP PROCEDURE MES.usp_FVN_Warehouse_Create; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '126';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55470, 'Migration 126 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '096')
    THROW 55471, 'Migration 096 must be applied before 126.', 1;
IF COL_LENGTH(N'dbo.FVN_Warehouse', N'IfsWarehouseCode') IS NULL OR COL_LENGTH(N'dbo.FVN_Warehouse', N'IfsLocationNo') IS NULL
    THROW 55472, 'dbo.FVN_Warehouse.IfsWarehouseCode / IfsLocationNo are missing (migrations 085 / 086).', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_Warehouse_Create', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Warehouse_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Warehouse_Create
    @SiteCode         nvarchar(30),
    @Name             nvarchar(200),
    @IfsWarehouseCode nvarchar(60),
    @LocationNo       nvarchar(100) = NULL,
    @ActorCode        nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @Name = LTRIM(RTRIM(ISNULL(@Name, N'')));
    SET @IfsWarehouseCode = NULLIF(LTRIM(RTRIM(ISNULL(@IfsWarehouseCode, N''))), N'');
    SET @LocationNo = NULLIF(LTRIM(RTRIM(ISNULL(@LocationNo, N''))), N'');

    IF @SiteCode = N'' THROW 57901, N'SiteCode là bắt buộc.', 1;
    IF @Name = N'' THROW 57902, N'Tên Kho là bắt buộc.', 1;
    IF @IfsWarehouseCode IS NULL THROW 57903, N'Kho PCTP phải gắn một Kho IFS (chọn Kho IFS của Site).', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 57904, N'ActorCode là bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 57905, N'Site chưa được khai báo (dbo.FVN_PCTPSite) hoặc đang ngừng dùng.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsWarehouse WHERE SiteCode = @SiteCode AND WarehouseCode = @IfsWarehouseCode AND IsActive = 1)
        THROW 57906, N'Kho IFS chưa có hoặc đã ngừng trong Site. Đồng bộ nhóm WAREHOUSE từ IFS rồi chọn lại.', 1;
    IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND IfsWarehouseCode = @IfsWarehouseCode AND IsActive = 1)
        THROW 57907, N'Kho IFS này đã được map cho một Kho PCTP khác của Site.', 1;
    IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND Name = @Name AND IsActive = 1)
        THROW 57908, N'Tên Kho đã tồn tại trong Site.', 1;
    IF @LocationNo IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND IsActive = 1)
            THROW 57909, N'Location chưa có hoặc đã ngừng trong IFS của Site. Đồng bộ INVENTORY_LOCATION từ IFS rồi chọn lại.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryLocation WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND WarehouseCode = @IfsWarehouseCode)
            THROW 57910, N'Location thuộc Kho IFS khác với Kho IFS đã chọn.', 1;
        IF EXISTS (SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode = @SiteCode AND IfsLocationNo = @LocationNo AND IsActive = 1)
            THROW 57911, N'Location này đã được Kho PCTP khác của Site dùng. Mỗi Kho một Location riêng.', 1;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Out TABLE (WarehouseId int NOT NULL);
        INSERT dbo.FVN_Warehouse (SiteCode, Name, IsActive, CreatedBy, IfsWarehouseCode, IfsLocationNo)
        OUTPUT INSERTED.WarehouseId INTO @Out (WarehouseId)
        VALUES (@SiteCode, @Name, 1, @ActorCode, @IfsWarehouseCode, @LocationNo);
        COMMIT TRANSACTION;
        SELECT @SiteCode AS SiteCode, o.WarehouseId, @Name AS Name, @IfsWarehouseCode AS IfsWarehouseCode, @LocationNo AS IfsLocationNo
        FROM @Out AS o;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '126')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('126', N'MES.usp_FVN_Warehouse_Create: tạo Kho PCTP gắn Site + Kho IFS (+ Location) trong một transaction');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '126';
GO
