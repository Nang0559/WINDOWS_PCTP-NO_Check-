/*
 Migration 142: typed delivery customer profile.
 Purpose: preserve the existing site/customer map and legacy ConfigKey, while moving
 business delivery behavior into typed master data. This migration does not seed
 values from ConfigKey because the old configuration's semantics must be explicitly mapped.
 Prerequisite: migration 092 (site-scoped customer map) and 141 (session confirm).
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    RETURN;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;

IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    RETURN;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_DeliveryCustomerProfile
        (
            SiteCode nvarchar(30) NOT NULL,
            CustomerNo nvarchar(30) NOT NULL,
            DeliveryMode varchar(10) NOT NULL,
            OrderSource varchar(20) NOT NULL,
            PartMappingPolicy varchar(40) NOT NULL,
            LabelProfile nvarchar(80) NOT NULL,
            RequirePoRelease bit NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_PoRelease DEFAULT(0),
            RequireShipment bit NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Shipment DEFAULT(1),
            RequirePick bit NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Pick DEFAULT(0),
            AllowGearGrouping bit NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Gear DEFAULT(0),
            IsActive bit NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Active DEFAULT(1),
            CreatedBy nvarchar(128) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Created DEFAULT(SYSUTCDATETIME()),
            UpdatedBy nvarchar(128) NOT NULL,
            UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfile_Updated DEFAULT(SYSUTCDATETIME()),
            RowVersion rowversion NOT NULL,
            CONSTRAINT PK_FVN_DeliveryCustomerProfile PRIMARY KEY(SiteCode,CustomerNo,DeliveryMode,OrderSource),
            CONSTRAINT FK_FVN_DeliveryCustomerProfile_CustomerMap
                FOREIGN KEY(SiteCode,CustomerNo) REFERENCES MES.FVN_CustomerMap(SiteCode,CustomerNo),
            CONSTRAINT CK_FVN_DeliveryCustomerProfile_Mode
                CHECK(DeliveryMode IN('MP','SP')),
            CONSTRAINT CK_FVN_DeliveryCustomerProfile_Source
                CHECK(OrderSource IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')),
            CONSTRAINT CK_FVN_DeliveryCustomerProfile_Mapping
                CHECK(PartMappingPolicy IN('CUSTOMER_CATALOG_FACTORY','CUSTOMER_FACTORY','CATALOG_FACTORY')),
            CONSTRAINT CK_FVN_DeliveryCustomerProfile_Label
                CHECK(LEN(LTRIM(RTRIM(LabelProfile))) BETWEEN 1 AND 80)
        );
        CREATE INDEX IX_FVN_DeliveryCustomerProfile_Active
            ON MES.FVN_DeliveryCustomerProfile(SiteCode,IsActive,CustomerNo)
            INCLUDE(DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,RequirePoRelease,RequireShipment,RequirePick);
    END;

    IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfileAudit',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_DeliveryCustomerProfileAudit
        (
            AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCustomerProfileAudit PRIMARY KEY,
            SiteCode nvarchar(30) NOT NULL,
            CustomerNo nvarchar(30) NOT NULL,
            DeliveryMode varchar(10) NOT NULL,
            OrderSource varchar(20) NOT NULL,
            ActionCode varchar(10) NOT NULL,
            BeforeJson nvarchar(max) NULL,
            AfterJson nvarchar(max) NOT NULL,
            ChangedBy nvarchar(128) NOT NULL,
            ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryCustomerProfileAudit_Changed DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT CK_FVN_DeliveryCustomerProfileAudit_Action CHECK(ActionCode IN('INSERT','UPDATE'))
        );
        CREATE INDEX IX_FVN_DeliveryCustomerProfileAudit_Profile
            ON MES.FVN_DeliveryCustomerProfileAudit(SiteCode,CustomerNo,DeliveryMode,OrderSource,ChangedAtUtc);
    END;

    IF OBJECT_ID(N'MES.tr_FVN_DeliveryCustomerProfileAudit_Immutable',N'TR') IS NULL
        EXEC(N'CREATE TRIGGER MES.tr_FVN_DeliveryCustomerProfileAudit_Immutable
        ON MES.FVN_DeliveryCustomerProfileAudit
        INSTEAD OF UPDATE, DELETE
        AS
        BEGIN
            SET NOCOUNT ON;
            THROW 58232, N''Delivery profile audit is append-only.'', 1;
        END;');

    IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerProfile_Save',N'P') IS NULL
        EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_Save AS RETURN 0;');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;

ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_Save
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(10),
    @OrderSource varchar(20),
    @PartMappingPolicy varchar(40),
    @LabelProfile nvarchar(80),
    @RequirePoRelease bit,
    @RequireShipment bit,
    @RequirePick bit,
    @AllowGearGrouping bit,
    @IsActive bit,
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @LabelProfile=LTRIM(RTRIM(ISNULL(@LabelProfile,N'')));
    SET @Actor=LTRIM(RTRIM(ISNULL(@Actor,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @LabelProfile=N'' OR @Actor=N''
        THROW 58224,N'Thiếu Site, Customer, LabelProfile hoặc Actor.',1;
    IF @DeliveryMode IS NULL OR @OrderSource IS NULL OR @PartMappingPolicy IS NULL
       OR @RequirePoRelease IS NULL OR @RequireShipment IS NULL OR @RequirePick IS NULL OR @AllowGearGrouping IS NULL OR @IsActive IS NULL
        THROW 58229,N'Thiếu trường cấu hình bắt buộc của Delivery Profile.',1;
    IF @DeliveryMode NOT IN('MP','SP')
        THROW 58225,N'DeliveryMode phải là MP hoặc SP.',1;
    IF @OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
        THROW 58226,N'OrderSource không hợp lệ.',1;
    IF @PartMappingPolicy NOT IN('CUSTOMER_CATALOG_FACTORY','CUSTOMER_FACTORY','CATALOG_FACTORY')
        THROW 58227,N'PartMappingPolicy không hợp lệ.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerMap
                  WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND IsActive=1)
        THROW 58228,N'Khách hàng chưa được khai báo/đang khóa tại Site này.',1;

    DECLARE @BeforeJson nvarchar(max), @AfterJson nvarchar(max), @ActionCode varchar(10);
    BEGIN TRANSACTION;
    SELECT @BeforeJson=(SELECT DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
           RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive,UpdatedBy,UpdatedAtUtc
      FROM MES.FVN_DeliveryCustomerProfile WITH(UPDLOCK,HOLDLOCK)
      WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource
      FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
    SET @ActionCode=CASE WHEN @BeforeJson IS NULL THEN 'INSERT' ELSE 'UPDATE' END;
    UPDATE MES.FVN_DeliveryCustomerProfile WITH(UPDLOCK,HOLDLOCK)
       SET OrderSource=@OrderSource,PartMappingPolicy=@PartMappingPolicy,
           LabelProfile=@LabelProfile,RequirePoRelease=@RequirePoRelease,RequireShipment=@RequireShipment,
           RequirePick=@RequirePick,AllowGearGrouping=@AllowGearGrouping,
           IsActive=@IsActive,UpdatedBy=@Actor,UpdatedAtUtc=SYSUTCDATETIME()
     WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
    IF @@ROWCOUNT=0
        INSERT MES.FVN_DeliveryCustomerProfile
          (SiteCode,CustomerNo,DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
           RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive,CreatedBy,UpdatedBy)
        VALUES
          (@SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@PartMappingPolicy,@LabelProfile,
           @RequirePoRelease,@RequireShipment,@RequirePick,@AllowGearGrouping,@IsActive,@Actor,@Actor);
    SELECT @AfterJson=(SELECT DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
           RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive,UpdatedBy,UpdatedAtUtc
      FROM MES.FVN_DeliveryCustomerProfile
      WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource
      FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
    INSERT MES.FVN_DeliveryCustomerProfileAudit
      (SiteCode,CustomerNo,DeliveryMode,OrderSource,ActionCode,BeforeJson,AfterJson,ChangedBy)
    VALUES(@SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@ActionCode,@BeforeJson,@AfterJson,@Actor);
    COMMIT TRANSACTION;
END;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;

IF OBJECT_ID(N'MES.vFVN_DeliveryCustomerProfile',N'V') IS NOT NULL
    DROP VIEW MES.vFVN_DeliveryCustomerProfile;
GO
CREATE VIEW MES.vFVN_DeliveryCustomerProfile
AS
SELECT m.SiteCode,m.CustomerNo,m.ConfigKey,m.ShortName,
       p.DeliveryMode,p.OrderSource,p.PartMappingPolicy,p.LabelProfile,
       p.RequirePoRelease,p.RequireShipment,p.RequirePick,p.AllowGearGrouping,p.IsActive AS ProfileIsActive,
       p.UpdatedBy,p.UpdatedAtUtc,p.RowVersion
FROM MES.FVN_CustomerMap m
LEFT JOIN MES.FVN_DeliveryCustomerProfile p
  ON p.SiteCode=m.SiteCode AND p.CustomerNo=m.CustomerNo;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;

IF OBJECT_ID(N'MES.vFVN_DeliveryCustomerProfile_Active',N'V') IS NOT NULL
    DROP VIEW MES.vFVN_DeliveryCustomerProfile_Active;
GO
CREATE VIEW MES.vFVN_DeliveryCustomerProfile_Active
AS
SELECT SiteCode,CustomerNo,DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
       RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,UpdatedBy,UpdatedAtUtc,RowVersion
FROM MES.FVN_DeliveryCustomerProfile
WHERE IsActive=1;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58220,N'Migration 142 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58221,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58222,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58223,N'Phải chạy migration 141 trước.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('142',N'Typed customer delivery profile separated from legacy HVN-PGH config');
GO

GO
IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerProfile_GetRequired',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_GetRequired AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_GetRequired
    @SiteCode nvarchar(30), @CustomerNo nvarchar(30), @DeliveryMode varchar(10), @OrderSource varchar(20)
AS
BEGIN
    SET NOCOUNT ON;
    IF @SiteCode IS NULL OR @CustomerNo IS NULL OR @DeliveryMode NOT IN('MP','SP') OR @OrderSource IS NULL
        THROW 58230,N'Site, Customer và DeliveryMode MP/SP là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.vFVN_DeliveryCustomerProfile_Active
                  WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource)
        THROW 58231,N'Khách hàng chưa có Delivery Profile hoạt động; không áp dụng mặc định.',1;
    SELECT * FROM MES.vFVN_DeliveryCustomerProfile_Active
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
END;
