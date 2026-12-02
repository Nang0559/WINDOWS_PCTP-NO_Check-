/*
Migration 150: restore legacy customer delivery configuration as SQL profile data.
Run after 149 in FVN_PCTP.
- Seeds the previously hand-coded delivery behavior for legacy customers 100001/100002/100003
  into active Site mappings only.
- Creates only missing active profile keys.
- Fills DeliveryConfigJson only when empty or {}. Never overwrites a user-configured JSON.
- Uses legacy table names/behavior, but runtime reads them from MES profile JSON.
- Does not insert or modify customer maps.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58350,N'Migration 150 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='149')
    THROW 58351,N'Phải chạy migration 149 trước.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfile',N'U') IS NULL
    THROW 58352,N'Thiếu MES.FVN_DeliveryCustomerProfile.',1;
IF COL_LENGTH(N'MES.FVN_DeliveryCustomerProfile',N'DeliveryConfigJson') IS NULL
    THROW 58353,N'Thiếu DeliveryConfigJson; hãy chạy lại migration 149.',1;
IF OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerProfile_Save',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_DeliveryCustomerConfig_Save',N'P') IS NULL
    THROW 58354,N'Thiếu procedure profile/config Save; kiểm tra migrations 142/149.',1;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58350,N'Migration 150 chỉ chạy trong FVN_PCTP.',1;
GO

DECLARE @Legacy TABLE
(
    CustomerNo nvarchar(30) PRIMARY KEY,
    ShortName nvarchar(80),
    RuntimeJson nvarchar(max)
);

INSERT @Legacy(CustomerNo,ShortName,RuntimeJson) VALUES
(N'100001',N'HVN',N'{
  "CustomerName":"Honda Việt Nam",
  "NhaMayMatchPatterns":["HON DA","HONDA VIETNAM"],
  "Delivery":{
    "TmpTable":"TMPPHIEUGIAOHANG",
    "IfsTable":"IFSPHIEUGIAOHANG",
    "DocQRTable":"DOCQRCODE",
    "ViewTablePrefix":"TMPPHIEUGIAOHANGView",
    "TmpTableSP":"TMPPHIEUGIAOHANG_SP",
    "IfsTableSP":"IFSPHIEUGIAOHANG_SP",
    "DocQRTableSP":"DOCQRCODE_SP",
    "TmpTableGiaoDB":"TMPPHIEUGIAOHANGDB",
    "IfsTableGiaoDB":"TMPPHIEUGIAOHANGDB_IFS",
    "DocQRTableGiaoDB":"DOCQRCODE_DB",
    "OrderTable":"",
    "OrderTableGiaoDacBiet":"FVN_Purchase_Order_HVNDB",
    "GearHistoryColumn":"",
    "CoGear":false,
    "CoLoaiSP":true,
    "DockCodeSP":"HVN",
    "CustomerNoIFS":"",
    "LabelDocQR":"Đọc QRCode theo thứ tự: FCC → HVN",
    "BatBuocPickChoGiao":false,
    "CoNhieuNhaMay":true,
    "AddNmMacDinh":1,
    "TenNhaMay":"",
    "NhaMayStrategy":"SHIP_ADDR_NO",
    "NhaMayShipAddrNo":1,
    "NhaMayShipAddrNoValue":"HON DA -VIET NAM- (NHA MAY VINH PHUC)",
    "NhaMayShipAddrOtherValue":"HON DA -VIET NAM- (NHA MAY HA NAM)",
    "LoadTheoNgay":false,
    "RequirePoRelNo":true,
    "CoHoanThanhYMVN":false,
    "DanhSachAddNm":[1]
  }
}'),
(N'100002',N'YMVN',N'{
  "CustomerName":"Yamaha Việt Nam",
  "NhaMayMatchPatterns":["YAMAHA"],
  "Delivery":{
    "TmpTable":"TMPPHIEUGIAOHANG_100002",
    "IfsTable":"IFSPHIEUGIAOHANG_100002",
    "DocQRTable":"YMVN_DOCQRCODE",
    "ViewTablePrefix":"TMPPHIEUGIAOHANGView_100002",
    "TmpTableSP":"SP_TMPPHIEUGIAOHANG",
    "IfsTableSP":"IFSPHIEUGIAOHANG_100002",
    "DocQRTableSP":"SP_DOCQRCODE",
    "TmpTableGiaoDB":"",
    "IfsTableGiaoDB":"",
    "DocQRTableGiaoDB":"",
    "OrderTable":"Purchase_Order_YMVN",
    "OrderTableGiaoDacBiet":"",
    "GearHistoryColumn":"Gear",
    "CoGear":true,
    "CoLoaiSP":true,
    "DockCodeSP":"VSP1",
    "CustomerNoIFS":"100002",
    "LabelDocQR":"Đọc QRCode theo thứ tự: FCC → YMVN",
    "BatBuocPickChoGiao":false,
    "CoNhieuNhaMay":false,
    "AddNmMacDinh":1,
    "TenNhaMay":"YAMAHA - VIET NAM",
    "NhaMayStrategy":"FIXED",
    "NhaMayShipAddrNo":1,
    "NhaMayShipAddrNoValue":"",
    "NhaMayShipAddrOtherValue":"",
    "LoadTheoNgay":false,
    "RequirePoRelNo":false,
    "CoHoanThanhYMVN":true,
    "DanhSachAddNm":[1]
  }
}'),
(N'100003',N'HONDA TRADING',N'{
  "CustomerName":"Honda Trading",
  "NhaMayMatchPatterns":["100003","HONDA TRADING"],
  "Delivery":{
    "TmpTable":"TMPPHIEUGIAOHANG_100003",
    "IfsTable":"IFSPHIEUGIAOHANG_100003",
    "DocQRTable":"DOCQRCODE_100003",
    "ViewTablePrefix":"TMPPHIEUGIAOHANGView_100003",
    "TmpTableSP":"",
    "IfsTableSP":"",
    "DocQRTableSP":"",
    "TmpTableGiaoDB":"",
    "IfsTableGiaoDB":"",
    "DocQRTableGiaoDB":"",
    "OrderTable":"Purchase_Order_HTN",
    "OrderTableGiaoDacBiet":"",
    "GearHistoryColumn":"",
    "CoGear":false,
    "CoLoaiSP":false,
    "DockCodeSP":"",
    "CustomerNoIFS":"",
    "LabelDocQR":"Đọc QRCode theo thứ tự: FCC → HTN",
    "BatBuocPickChoGiao":true,
    "CoNhieuNhaMay":false,
    "AddNmMacDinh":1,
    "TenNhaMay":"Honda Trading 100003",
    "NhaMayStrategy":"FIXED",
    "NhaMayShipAddrNo":1,
    "NhaMayShipAddrNoValue":"",
    "NhaMayShipAddrOtherValue":"",
    "LoadTheoNgay":true,
    "RequirePoRelNo":false,
    "CoHoanThanhYMVN":true,
    "DanhSachAddNm":[1]
  }
}');

IF EXISTS(SELECT 1 FROM @Legacy WHERE ISJSON(RuntimeJson)<>1)
    THROW 58355,N'JSON legacy seed không hợp lệ.',1;
IF EXISTS
(
    SELECT 1 FROM @Legacy l
    WHERE NOT EXISTS
    (SELECT 1 FROM MES.FVN_CustomerMap c
     WHERE c.CustomerNo=l.CustomerNo AND c.IsActive=1)
)
    PRINT N'Chú ý: một số khách hàng legacy chưa được map active tại Site; seed sẽ chỉ áp dụng cho mapping active hiện có.';

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Site nvarchar(30),@Customer nvarchar(30),@Name nvarchar(80),@Json nvarchar(max),
            @Mode varchar(10),@Source varchar(20),@Policy varchar(40),
            @Po bit,@Shipment bit,@Pick bit,@Gear bit,@Label nvarchar(80),
            @Actor nvarchar(128)=N'MIGRATION-150-LEGACY-RESTORE',
            @BeforeJson nvarchar(max);

    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT m.SiteCode,m.CustomerNo,l.ShortName,l.RuntimeJson
    FROM MES.FVN_CustomerMap m
    INNER JOIN @Legacy l ON l.CustomerNo=m.CustomerNo
    WHERE m.IsActive=1
    ORDER BY m.SiteCode,m.CustomerNo;
    OPEN c;
    FETCH NEXT FROM c INTO @Site,@Customer,@Name,@Json;
    WHILE @@FETCH_STATUS=0
    BEGIN
        DECLARE p CURSOR LOCAL FAST_FORWARD FOR
        SELECT v.DeliveryMode,v.OrderSource,v.RequirePoRelease,v.RequireShipment,
               v.RequirePick,v.AllowGearGrouping,v.LabelProfile
        FROM (VALUES
          ('MP','IFS',1,0,0,0,'LEGACY_HVN'),
          ('MP','TABLE_ORDER',0,0,0,1,'LEGACY_TABLE_ORDER'),
          ('SP','TABLE_ORDER',0,0,0,1,'LEGACY_TABLE_ORDER')
        ) v(DeliveryMode,OrderSource,RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,LabelProfile)
        WHERE (@Customer=N'100001' AND v.DeliveryMode='MP' AND v.OrderSource='IFS')
           OR (@Customer=N'100002' AND v.OrderSource='TABLE_ORDER')
           OR (@Customer=N'100003' AND v.DeliveryMode='MP' AND v.OrderSource='TABLE_ORDER');
        OPEN p;
        FETCH NEXT FROM p INTO @Mode,@Source,@Po,@Shipment,@Pick,@Gear,@Label;
        WHILE @@FETCH_STATUS=0
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryCustomerProfile
                WHERE SiteCode=@Site AND CustomerNo=@Customer
                  AND DeliveryMode=@Mode AND OrderSource=@Source)
            BEGIN
                EXEC MES.usp_FVN_DeliveryCustomerProfile_Save
                    @SiteCode=@Site,@CustomerNo=@Customer,@DeliveryMode=@Mode,@OrderSource=@Source,
                    @PartMappingPolicy='CUSTOMER_CATALOG_FACTORY',@LabelProfile=@Label,
                    @RequirePoRelease=@Po,@RequireShipment=@Shipment,@RequirePick=@Pick,
                    @AllowGearGrouping=@Gear,@IsActive=1,@Actor=@Actor;
            END;

            SELECT @BeforeJson=DeliveryConfigJson
            FROM MES.FVN_DeliveryCustomerProfile
            WHERE SiteCode=@Site AND CustomerNo=@Customer
              AND DeliveryMode=@Mode AND OrderSource=@Source AND IsActive=1;

            IF @BeforeJson IS NOT NULL AND (LTRIM(RTRIM(@BeforeJson))=N'{}' OR LTRIM(RTRIM(@BeforeJson))=N'')
            BEGIN
                EXEC MES.usp_FVN_DeliveryCustomerConfig_Save
                    @SiteCode=@Site,@CustomerNo=@Customer,@DeliveryMode=@Mode,@OrderSource=@Source,
                    @DeliveryConfigJson=@Json,@Actor=@Actor;
            END;
            SET @BeforeJson=NULL;
            FETCH NEXT FROM p INTO @Mode,@Source,@Po,@Shipment,@Pick,@Gear,@Label;
        END;
        CLOSE p;
        DEALLOCATE p;
        FETCH NEXT FROM c INTO @Site,@Customer,@Name,@Json;
    END;
    CLOSE c;
    DEALLOCATE c;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='150')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('150',N'Restore legacy customer delivery profiles as SQL runtime data');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT SiteCode,CustomerNo,DeliveryMode,OrderSource,IsActive,
       CASE WHEN DeliveryConfigJson IS NULL OR DeliveryConfigJson=N'{}' THEN 0 ELSE 1 END AS HasRuntimeConfig
FROM MES.FVN_DeliveryCustomerProfile
WHERE CustomerNo IN(N'100001',N'100002',N'100003')
ORDER BY SiteCode,CustomerNo,DeliveryMode,OrderSource;
GO
