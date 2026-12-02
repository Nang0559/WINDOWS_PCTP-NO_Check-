/*
 Migration 149: customer-specific delivery configuration is data, not a compiled registry.
 Prerequisites: 142 (typed delivery profiles), 148 (customer administration/audit).
 SQL Server 2016 RTM+, compatibility level 130.
 This migration adds a JSON configuration payload per Site/Customer/Mode/Source profile.
 It intentionally does not seed legacy customer numbers. Existing profiles receive {} and
 must be configured explicitly before the runtime resolver treats them as executable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58300,N'Migration 149 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 58301,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58302,N'Phải chạy migration 142 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='148')
    THROW 58303,N'Phải chạy migration 148 trước.',1;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58300,N'Migration 149 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile',N'U') IS NULL
    THROW 58314,N'Thiếu MES.FVN_DeliveryCustomerProfile.',1;

/* Execute each schema change dynamically so SQL Server does not compile
   the CHECK expression against the pre-ALTER table metadata. */
IF COL_LENGTH(N'MES.FVN_DeliveryCustomerProfile',N'DeliveryConfigJson') IS NULL
    EXEC(N'ALTER TABLE MES.FVN_DeliveryCustomerProfile
      ADD DeliveryConfigJson nvarchar(max) NOT NULL
          CONSTRAINT DF_FVN_DeliveryCustomerProfile_ConfigJson DEFAULT(N''{}'') WITH VALUES;');
GO
IF COL_LENGTH(N'MES.FVN_DeliveryCustomerProfile',N'DeliveryConfigJson') IS NULL
    THROW 58315,N'Không tạo được cột DeliveryConfigJson trong MES.FVN_DeliveryCustomerProfile.',1;
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints
              WHERE parent_object_id=OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile')
                AND name=N'CK_FVN_DeliveryCustomerProfile_ConfigJson')
    EXEC(N'ALTER TABLE MES.FVN_DeliveryCustomerProfile
      ADD CONSTRAINT CK_FVN_DeliveryCustomerProfile_ConfigJson
          CHECK(ISJSON(DeliveryConfigJson)=1);');
GO
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerConfigAudit',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DeliveryCustomerConfigAudit
    (
        AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCustomerConfigAudit PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(30) NOT NULL,
        DeliveryMode varchar(10) NOT NULL,
        OrderSource varchar(20) NOT NULL,
        BeforeJson nvarchar(max) NULL,
        AfterJson nvarchar(max) NOT NULL,
        ChangedBy nvarchar(128) NOT NULL,
        ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerConfigAudit_Changed DEFAULT(SYSUTCDATETIME())
    );
    CREATE INDEX IX_FVN_DeliveryCustomerConfigAudit_Profile
      ON MES.FVN_DeliveryCustomerConfigAudit(SiteCode,CustomerNo,DeliveryMode,OrderSource,ChangedAtUtc);
    EXEC(N'CREATE TRIGGER MES.tr_FVN_DeliveryCustomerConfigAudit_Immutable
      ON MES.FVN_DeliveryCustomerConfigAudit INSTEAD OF UPDATE,DELETE AS
      BEGIN SET NOCOUNT ON; THROW 58304,N''Delivery config audit is append-only.'',1; END;');
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerConfig_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_Save
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(10),
    @OrderSource varchar(20),
    @DeliveryConfigJson nvarchar(max),
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @Actor=LTRIM(RTRIM(ISNULL(@Actor,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @Actor=N'' OR @DeliveryConfigJson IS NULL
        THROW 58305,N'Site, Customer, Actor và JSON cấu hình là bắt buộc.',1;
    IF ISJSON(@DeliveryConfigJson)<>1
        THROW 58306,N'DeliveryConfigJson không phải JSON hợp lệ.',1;
    IF @DeliveryMode NOT IN('MP','SP') OR @OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
        THROW 58307,N'DeliveryMode/OrderSource không hợp lệ.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryCustomerProfile
      WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
        AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource AND IsActive=1)
        THROW 58308,N'Không tìm thấy Delivery Profile đang hoạt động.',1;

    /* Identifiers are metadata, not free SQL fragments. Enforce safe tokens here;
       runtime code must still use the central identifier validator/quoting helper. */
    IF EXISTS
    (
      SELECT 1 FROM OPENJSON(@DeliveryConfigJson, N'$.Delivery')
      WHERE [key] IN('TmpTable','IfsTable','DocQRTable','ViewTablePrefix','TmpTableSP',
        'IfsTableSP','DocQRTableSP','TmpTableGiaoDB','IfsTableGiaoDB','DocQRTableGiaoDB','OrderTable','OrderTableGiaoDacBiet','GearHistoryColumn')
        AND (type<>1 OR value LIKE N'%[^A-Za-z0-9_]%' OR LEN(value)>128)
    )
        THROW 58309,N'Tên đối tượng trong JSON chỉ được chứa A-Z, a-z, 0-9 và dấu gạch dưới.',1;

    IF EXISTS(SELECT 1 FROM OPENJSON(@DeliveryConfigJson, N'$.Delivery')
              WHERE [key] IN('NhaMayCase','DockFilterExpr') AND type=1
                AND NULLIF(LTRIM(RTRIM(value)),N'') IS NOT NULL)
        THROW 58312,N'Delivery.NhaMayCase/DockFilterExpr không nhận SQL expression tự do.',1;
    BEGIN TRY
      BEGIN TRANSACTION;
      DECLARE @Before nvarchar(max);
      SELECT @Before=DeliveryConfigJson
      FROM MES.FVN_DeliveryCustomerProfile WITH(UPDLOCK,HOLDLOCK)
      WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
        AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
      UPDATE MES.FVN_DeliveryCustomerProfile
        SET DeliveryConfigJson=@DeliveryConfigJson,UpdatedBy=@Actor,UpdatedAtUtc=SYSUTCDATETIME()
      WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
        AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
      INSERT MES.FVN_DeliveryCustomerConfigAudit
        (SiteCode,CustomerNo,DeliveryMode,OrderSource,BeforeJson,AfterJson,ChangedBy)
      VALUES(@SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@Before,@DeliveryConfigJson,@Actor);
      COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
      THROW;
    END CATCH;
    SELECT @SiteCode AS SiteCode,@CustomerNo AS CustomerNo,
           @DeliveryMode AS DeliveryMode,@OrderSource AS OrderSource,
           DeliveryConfigJson,UpdatedBy,UpdatedAtUtc
    FROM MES.FVN_DeliveryCustomerProfile
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
      AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerConfig_Resolve',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_Resolve
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(10),
    @OrderSource varchar(20)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.SiteCode,p.CustomerNo,c.ShortName,p.DeliveryMode,p.OrderSource,
           p.PartMappingPolicy,p.LabelProfile,p.RequirePoRelease,p.RequireShipment,
           p.RequirePick,p.AllowGearGrouping,p.DeliveryConfigJson
    FROM MES.FVN_DeliveryCustomerProfile p
    INNER JOIN MES.FVN_CustomerMap c
      ON c.SiteCode=p.SiteCode AND c.CustomerNo=p.CustomerNo AND c.IsActive=1
    WHERE p.SiteCode=@SiteCode AND p.CustomerNo=@CustomerNo
      AND p.DeliveryMode=@DeliveryMode AND p.OrderSource=@OrderSource AND p.IsActive=1;
    IF @@ROWCOUNT=0
        THROW 58310,N'Không có customer delivery profile đang hoạt động cho Site/Customer/Mode/Source này.',1;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerConfig_ResolveAny',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_ResolveAny AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerConfig_ResolveAny
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP(1) p.SiteCode,p.CustomerNo,c.ShortName,p.DeliveryMode,p.OrderSource,
           p.PartMappingPolicy,p.LabelProfile,p.RequirePoRelease,p.RequireShipment,
           p.RequirePick,p.AllowGearGrouping,p.DeliveryConfigJson
    FROM MES.FVN_DeliveryCustomerProfile p
    INNER JOIN MES.FVN_CustomerMap c
      ON c.SiteCode=p.SiteCode AND c.CustomerNo=p.CustomerNo AND c.IsActive=1
    WHERE p.SiteCode=@SiteCode AND p.CustomerNo=@CustomerNo AND p.IsActive=1
    ORDER BY CASE WHEN p.DeliveryConfigJson IS NOT NULL AND p.DeliveryConfigJson<>N'{}' THEN 0 ELSE 1 END,
             CASE p.DeliveryMode WHEN 'MP' THEN 0 ELSE 1 END,
             CASE p.OrderSource WHEN 'IFS' THEN 0 WHEN 'UPLOAD' THEN 1 WHEN 'TABLE_ORDER' THEN 2 ELSE 3 END;
    IF @@ROWCOUNT=0
        THROW 58313,N'Khách hàng chưa có Delivery Profile hoạt động tại Site này.',1;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='149')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('149',N'Dynamic customer delivery configuration JSON and resolver');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='149';
GO
