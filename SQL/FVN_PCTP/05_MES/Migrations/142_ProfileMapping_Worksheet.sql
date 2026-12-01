/*
Migration 142 profile mapping worksheet.
This is intentionally NOT auto-seeding from ConfigKey. Fill CustomerNo from
MES.FVN_CustomerMap and confirm the profile values with the delivery owner.
Rows are explicit per Site + Customer + MP/SP. The script aborts while any
placeholder remains, or when a profile/customer/site is invalid.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58240,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile',N'U') IS NULL
    THROW 58241,N'Chưa chạy migration 142.',1;
IF OBJECT_ID(N'MES.FVN_CustomerMap',N'U') IS NULL
    THROW 58242,N'Thiếu MES.FVN_CustomerMap.',1;

DECLARE @ProfileMap TABLE
(
    BusinessAlias nvarchar(30) NOT NULL,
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
Known legacy customer IDs from CustomerTableConfig / migration 089:
  HVN=100001; YMVN=100002; Honda Trading/HTN=100003.
GiaoDB is an OrderSource for HVN's special DB order path, not a CustomerNo.
The following rows document the legacy combinations to review. They are examples
inside a comment, not automatic inserts. Confirm actual SiteCode, current order
source, part mapping and label profile with the owner before uncommenting.
INSERT @ProfileMap VALUES
(N'HVN',N'<SiteCode>',N'100001','MP','IFS','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',1,1,0,0,1),
(N'HVN-SP',N'<SiteCode>',N'100001','SP','IFS','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',1,1,0,0,1),
(N'HVN-GiaoDB',N'<SiteCode>',N'100001','MP','GIAODB','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',1,1,0,0,1),
(N'HTN',N'<SiteCode>',N'100003','MP','TABLE_ORDER','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',0,1,1,0,1),
(N'YMVN',N'<SiteCode>',N'100002','MP','TABLE_ORDER','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',0,1,0,1,1),
(N'YMVN-SP',N'<SiteCode>',N'100002','SP','TABLE_ORDER','<CONFIRM_MAPPING_POLICY>',N'<CONFIRM_LABEL_PROFILE>',0,1,0,1,1);
Do not assume these source/mode combinations are current for every Site. Query
the active map below, verify against current customer configuration, then copy
only approved rows into the @ProfileMap insert. Placeholder values intentionally
fail the validation below.
*/

IF NOT EXISTS(SELECT 1 FROM @ProfileMap)
    THROW 58243,N'Worksheet chưa có mapping tường minh. Hãy điền @ProfileMap rồi chạy lại.',1;
IF EXISTS(SELECT 1 FROM @ProfileMap WHERE
    SiteCode LIKE N'<%' OR CustomerNo LIKE N'<%' OR LabelProfile LIKE N'<%'
    OR DeliveryMode NOT IN('MP','SP')
    OR OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
    OR PartMappingPolicy NOT IN('CUSTOMER_CATALOG_FACTORY','CUSTOMER_FACTORY','CATALOG_FACTORY'))
    THROW 58244,N'Mapping còn placeholder hoặc giá trị không hợp lệ.',1;
SELECT SiteCode,CustomerNo,ConfigKey,ShortName,IsActive
FROM MES.FVN_CustomerMap
WHERE CustomerNo IN(N'100001',N'100002',N'100003')
ORDER BY SiteCode,CustomerNo;

IF EXISTS(SELECT 1 FROM @ProfileMap p
          LEFT JOIN MES.FVN_CustomerMap c ON c.SiteCode=p.SiteCode AND c.CustomerNo=p.CustomerNo AND c.IsActive=1
          WHERE c.CustomerNo IS NULL)
    THROW 58245,N'Mapping có Site/Customer không tồn tại hoặc đã khóa.',1;

BEGIN TRANSACTION;
DECLARE @Actor nvarchar(128)=N'PROFILE-MAPPING-REVIEW';
DECLARE @mapped int=0;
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
    SET @mapped+=1;
    FETCH NEXT FROM cur INTO @SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@PartMappingPolicy,
        @LabelProfile,@RequirePoRelease,@RequireShipment,@RequirePick,@AllowGearGrouping,@IsActive;
END;
CLOSE cur;
DEALLOCATE cur;
COMMIT TRANSACTION;
SELECT @mapped AS ProfilesMapped;
