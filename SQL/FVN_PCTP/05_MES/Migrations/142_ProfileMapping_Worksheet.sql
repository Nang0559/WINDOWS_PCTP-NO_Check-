/*
Migration 142 profile mapping worksheet — dynamic customer list.
Do not seed a fixed list of customers and do not derive profile values from ConfigKey.
IFS is the customer master; MES.FVN_CustomerMap is the Site-specific PCTP allow-list.
After migration 148, customer mappings can be added/edited/deactivated through the
Customer Administration UI/procedures. This worksheet is only for explicit initial
profile configuration or controlled bulk setup.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58240,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile',N'U') IS NULL
    THROW 58241,N'Chưa chạy migration 142.',1;
IF OBJECT_ID(N'MES.FVN_CustomerMap',N'U') IS NULL
    THROW 58242,N'Thiếu MES.FVN_CustomerMap.',1;

-- Review all mapped customers; no CustomerNo filter or hard-coded customer list.
SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive
FROM MES.FVN_CustomerMap
ORDER BY SiteCode,CustomerNo;

DECLARE @ProfileMap TABLE
(
    SiteCode nvarchar(30) NOT NULL,
    CustomerNo nvarchar(30) NOT NULL,
    DeliveryMode varchar(10) NOT NULL,
    OrderSource varchar(20) NOT NULL,
    PartMappingPolicy varchar(40) NOT NULL,
    LabelProfile nvarchar(80) NOT NULL,
    RequirePoRelease bit NOT NULL,
    RequireShipment bit NOT NULL,
    RequirePick bit NOT NULL,
    AllowGearGrouping bit NOT NULL,
    IsActive bit NOT NULL,
    PRIMARY KEY(SiteCode,CustomerNo,DeliveryMode,OrderSource)
);

/*
Add only owner-approved rows. Example shape (replace every value):
INSERT @ProfileMap VALUES
(N'<SiteCode>',N'<CustomerNo>','MP','IFS',
 'CUSTOMER_CATALOG_FACTORY',N'<RegisteredLabelProfile>',1,1,0,0,1);
Do not copy a customer's flags or source/mode to another customer without review.
*/

IF NOT EXISTS(SELECT 1 FROM @ProfileMap)
    THROW 58243,N'Worksheet @ProfileMap đang rỗng. Nếu cấu hình profile qua UI thì không cần chạy worksheet này; nếu chạy worksheet, hãy điền các dòng đã được xác nhận.',1;
IF EXISTS(SELECT 1 FROM @ProfileMap WHERE
    SiteCode LIKE N'<%' OR CustomerNo LIKE N'<%' OR LabelProfile LIKE N'<%'
    OR DeliveryMode NOT IN('MP','SP')
    OR OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
    OR PartMappingPolicy NOT IN('CUSTOMER_CATALOG_FACTORY','CUSTOMER_FACTORY','CATALOG_FACTORY'))
    THROW 58244,N'Mapping còn placeholder hoặc giá trị không hợp lệ.',1;
IF EXISTS(SELECT 1 FROM @ProfileMap p
          LEFT JOIN MES.FVN_CustomerMap c
            ON c.SiteCode=p.SiteCode AND c.CustomerNo=p.CustomerNo AND c.IsActive=1
          WHERE c.CustomerNo IS NULL)
    THROW 58245,N'Mapping có Site/Customer không tồn tại hoặc đã khóa.',1;

BEGIN TRANSACTION;
DECLARE @Actor nvarchar(128)=N'PROFILE-MAPPING-REVIEW';
DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@DeliveryMode varchar(10),
        @OrderSource varchar(20),@PartMappingPolicy varchar(40),@LabelProfile nvarchar(80),
        @RequirePoRelease bit,@RequireShipment bit,@RequirePick bit,@AllowGearGrouping bit,@IsActive bit;
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
SELECT SiteCode,CustomerNo,DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
       RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive
FROM @ProfileMap;
OPEN cur;
FETCH NEXT FROM cur INTO @SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@PartMappingPolicy,
    @LabelProfile,@RequirePoRelease,@RequireShipment,@RequirePick,@AllowGearGrouping,@IsActive;
WHILE @@FETCH_STATUS=0
BEGIN
    EXEC MES.usp_FVN_DeliveryCustomerProfile_Save
        @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@DeliveryMode=@DeliveryMode,
        @OrderSource=@OrderSource,@PartMappingPolicy=@PartMappingPolicy,@LabelProfile=@LabelProfile,
        @RequirePoRelease=@RequirePoRelease,@RequireShipment=@RequireShipment,@RequirePick=@RequirePick,
        @AllowGearGrouping=@AllowGearGrouping,@IsActive=@IsActive,@Actor=@Actor;
    FETCH NEXT FROM cur INTO @SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@PartMappingPolicy,
        @LabelProfile,@RequirePoRelease,@RequireShipment,@RequirePick,@AllowGearGrouping,@IsActive;
END;
CLOSE cur;
DEALLOCATE cur;
COMMIT TRANSACTION;
SELECT COUNT(*) AS ProfilesSubmitted FROM @ProfileMap;
