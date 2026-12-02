/*
 Migration 148: dynamic customer and delivery-profile administration.
 Prerequisites: 092 (site-scoped CustomerMap), 142 (typed delivery profile).
 Customer master remains IFS-owned/read-only. PCTP administrators map IFS customers
 to each active Site; they do not create customers in IFS from this database.
 "Delete" is a safe deactivation: historical profile/session/delivery references
 are preserved. Re-enable by using the Save procedures with IsActive=1.
 SQL Server 2016 RTM+, database compatibility level 130.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58280,N'Migration 148 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58281,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58282,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58283,N'Phải chạy migration 142 trước.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_CustomerMapAudit',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_CustomerMapAudit
        (
            AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerMapAudit PRIMARY KEY,
            SiteCode nvarchar(30) NOT NULL,
            CustomerNo nvarchar(30) NOT NULL,
            ActionCode varchar(20) NOT NULL,
            BeforeJson nvarchar(max) NULL,
            AfterJson nvarchar(max) NULL,
            ChangedBy nvarchar(100) NOT NULL,
            ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerMapAudit_Changed DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT CK_FVN_CustomerMapAudit_Action CHECK(ActionCode IN('INSERT','UPDATE','DEACTIVATE'))
        );
        CREATE INDEX IX_FVN_CustomerMapAudit_Key
            ON MES.FVN_CustomerMapAudit(SiteCode,CustomerNo,ChangedAtUtc);
    END;

    IF EXISTS
       (SELECT SiteCode,ConfigKey FROM MES.FVN_CustomerMap
        WHERE IsActive=1 AND ConfigKey IS NOT NULL
        GROUP BY SiteCode,ConfigKey HAVING COUNT(*)>1)
        THROW 58292,N'Có ConfigKey trùng trong cùng Site; hãy xử lý trước migration 148.',1;

    IF NOT EXISTS(SELECT 1 FROM sys.indexes
                  WHERE object_id=OBJECT_ID(N'MES.FVN_CustomerMap')
                    AND name=N'UX_FVN_CustomerMap_Site_ConfigKey_Active')
        CREATE UNIQUE INDEX UX_FVN_CustomerMap_Site_ConfigKey_Active
            ON MES.FVN_CustomerMap(SiteCode,ConfigKey)
            WHERE IsActive=1 AND ConfigKey IS NOT NULL;

    IF OBJECT_ID(N'MES.tr_FVN_CustomerMapAudit_Immutable',N'TR') IS NULL
        EXEC(N'CREATE TRIGGER MES.tr_FVN_CustomerMapAudit_Immutable
        ON MES.FVN_CustomerMapAudit
        INSTEAD OF UPDATE, DELETE
        AS
        BEGIN
            SET NOCOUNT ON;
            THROW 58284, N''Customer map audit is append-only.'', 1;
        END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58280,N'Migration 148 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58282,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58283,N'Phải chạy migration 142 trước.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerMap_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerMap_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerMap_Save
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @ConfigKey nvarchar(30)=NULL,
    @ShortName nvarchar(60)=NULL,
    @IsActive bit=1,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @ConfigKey=NULLIF(LTRIM(RTRIM(ISNULL(@ConfigKey,N''))),N'');
    SET @ShortName=NULLIF(LTRIM(RTRIM(ISNULL(@ShortName,N''))),N'');
    SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @ActorCode=N''
        THROW 58285,N'Thiếu SiteCode, CustomerNo hoặc ActorCode.',1;
    IF @IsActive IS NULL THROW 58286,N'IsActive là bắt buộc.',1;

    SELECT @SiteCode=SiteCode
    FROM dbo.FVN_PCTPSite
    WHERE SiteCode=@SiteCode AND IsActive=1;
    IF @@ROWCOUNT=0 THROW 58287,N'Site không tồn tại hoặc đã ngừng hoạt động.',1;

    IF @IsActive=1 AND NOT EXISTS
       (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo AND IsPresentInIfs=1)
        THROW 58288,N'Khách hàng chưa được đồng bộ từ IFS hoặc không còn hiện diện trong IFS.',1;

    IF @ConfigKey IS NOT NULL AND @IsActive=1
       AND EXISTS(SELECT 1 FROM MES.FVN_CustomerMap
                 WHERE SiteCode=@SiteCode AND ConfigKey=@ConfigKey
                   AND IsActive=1 AND CustomerNo<>@CustomerNo)
        THROW 58289,N'ConfigKey đã được gán cho khách hàng khác trong Site.',1;

    DECLARE @BeforeJson nvarchar(max),@AfterJson nvarchar(max),@ActionCode varchar(20);
    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @BeforeJson=(SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,
                                   CreatedBy,CreatedAtUtc,UpdatedBy,UpdatedAtUtc
                            FROM MES.FVN_CustomerMap WITH(UPDLOCK,HOLDLOCK)
                            WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
                            FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
        SET @ActionCode=CASE WHEN @BeforeJson IS NULL THEN 'INSERT' ELSE 'UPDATE' END;

        UPDATE MES.FVN_CustomerMap WITH(UPDLOCK,HOLDLOCK)
           SET ConfigKey=@ConfigKey,ShortName=@ShortName,IsActive=@IsActive,
               UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
         WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo;
        IF @@ROWCOUNT=0
            INSERT MES.FVN_CustomerMap
                (SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,CreatedBy)
            VALUES(@SiteCode,@CustomerNo,@ConfigKey,@ShortName,@IsActive,@ActorCode);

        SELECT @AfterJson=(SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,
                                  CreatedBy,CreatedAtUtc,UpdatedBy,UpdatedAtUtc
                           FROM MES.FVN_CustomerMap
                           WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
                           FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
        INSERT MES.FVN_CustomerMapAudit
            (SiteCode,CustomerNo,ActionCode,BeforeJson,AfterJson,ChangedBy)
        VALUES(@SiteCode,@CustomerNo,@ActionCode,@BeforeJson,@AfterJson,@ActorCode);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,UpdatedBy,UpdatedAtUtc
    FROM MES.FVN_CustomerMap
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo;
END;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58280,N'Migration 148 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58282,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58283,N'Phải chạy migration 142 trước.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerProfile_Delete',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_Delete AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryCustomerProfile_Delete
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(10),
    @OrderSource varchar(20),
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @PartMappingPolicy varchar(40),@LabelProfile nvarchar(80),
            @RequirePoRelease bit,@RequireShipment bit,@RequirePick bit,
            @AllowGearGrouping bit,@IsActive bit;

    SELECT @PartMappingPolicy=PartMappingPolicy,@LabelProfile=LabelProfile,
           @RequirePoRelease=RequirePoRelease,@RequireShipment=RequireShipment,
           @RequirePick=RequirePick,@AllowGearGrouping=AllowGearGrouping,@IsActive=IsActive
    FROM MES.FVN_DeliveryCustomerProfile
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
      AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;
    IF @PartMappingPolicy IS NULL
        THROW 58290,N'Delivery Profile không tồn tại.',1;
    IF @IsActive=0
    BEGIN
        SELECT CAST(0 AS bit) AS Changed,N'Đã ngừng hoạt động trước đó.' AS Message;
        RETURN;
    END;

    /* Delete in UI is a logical delete; profile audit and history remain intact. */
    EXEC MES.usp_FVN_DeliveryCustomerProfile_Save
        @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,
        @DeliveryMode=@DeliveryMode,@OrderSource=@OrderSource,
        @PartMappingPolicy=@PartMappingPolicy,@LabelProfile=@LabelProfile,
        @RequirePoRelease=@RequirePoRelease,@RequireShipment=@RequireShipment,
        @RequirePick=@RequirePick,@AllowGearGrouping=@AllowGearGrouping,
        @IsActive=0,@Actor=@Actor;

    SELECT CAST(1 AS bit) AS Changed,N'Delivery Profile đã được ngừng hoạt động; lịch sử được giữ nguyên.' AS Message;
END;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58280,N'Migration 148 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58282,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58283,N'Phải chạy migration 142 trước.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerMap_Delete',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerMap_Delete AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerMap_Delete
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @ActorCode=N''
        THROW 58285,N'Thiếu SiteCode, CustomerNo hoặc ActorCode.',1;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerMap
                  WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo)
        THROW 58291,N'Customer mapping không tồn tại.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        /* Deactivate each active profile first, while the customer map is still active.
           Save procedure writes the profile audit record and retains all history. */
        DECLARE @Mode varchar(10),@Source varchar(20),@Policy varchar(40),@Label nvarchar(80),
                @Po bit,@Ship bit,@Pick bit,@Gear bit,@ProfileActive bit;
        DECLARE profile_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
                   RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive
            FROM MES.FVN_DeliveryCustomerProfile
            WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND IsActive=1;
        OPEN profile_cursor;
        FETCH NEXT FROM profile_cursor INTO @Mode,@Source,@Policy,@Label,@Po,@Ship,@Pick,@Gear,@ProfileActive;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_DeliveryCustomerProfile_Save
                @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,
                @DeliveryMode=@Mode,@OrderSource=@Source,
                @PartMappingPolicy=@Policy,@LabelProfile=@Label,
                @RequirePoRelease=@Po,@RequireShipment=@Ship,@RequirePick=@Pick,
                @AllowGearGrouping=@Gear,@IsActive=0,@Actor=@ActorCode;
            FETCH NEXT FROM profile_cursor INTO @Mode,@Source,@Policy,@Label,@Po,@Ship,@Pick,@Gear,@ProfileActive;
        END;
        CLOSE profile_cursor;
        DEALLOCATE profile_cursor;

        DECLARE @BeforeJson nvarchar(max),@AfterJson nvarchar(max);
        SELECT @BeforeJson=(SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,
                                   CreatedBy,CreatedAtUtc,UpdatedBy,UpdatedAtUtc
                            FROM MES.FVN_CustomerMap WITH(UPDLOCK,HOLDLOCK)
                            WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
                            FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
        UPDATE MES.FVN_CustomerMap
           SET IsActive=0,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
         WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND IsActive=1;

        SELECT @AfterJson=(SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive,
                                  CreatedBy,CreatedAtUtc,UpdatedBy,UpdatedAtUtc
                           FROM MES.FVN_CustomerMap
                           WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
                           FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
        IF @BeforeJson<>@AfterJson
            INSERT MES.FVN_CustomerMapAudit
                (SiteCode,CustomerNo,ActionCode,BeforeJson,AfterJson,ChangedBy)
            VALUES(@SiteCode,@CustomerNo,'DEACTIVATE',@BeforeJson,@AfterJson,@ActorCode);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','profile_cursor')>=0 CLOSE profile_cursor;
        IF CURSOR_STATUS('local','profile_cursor')>-3 DEALLOCATE profile_cursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT CAST(1 AS bit) AS Changed,N'Khách hàng đã được ngừng hoạt động tại Site; profile và lịch sử được giữ nguyên.' AS Message;
END;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58280,N'Migration 148 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='092')
    THROW 58282,N'Phải chạy migration 092 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58283,N'Phải chạy migration 142 trước.',1;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='148')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('148',N'Dynamic customer and delivery profile administration with safe deactivation and audit');
GO
IF OBJECT_ID(N'MES.FVN_CustomerMapAudit',N'U') IS NOT NULL
    DENY ALTER ON OBJECT::MES.FVN_CustomerMapAudit TO public;
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='148';
GO
