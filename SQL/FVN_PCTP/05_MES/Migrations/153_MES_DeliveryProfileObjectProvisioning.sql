/*
Migration 153: complete Delivery Profile object provisioning and readiness.
Prerequisites: 016 (canonical IFS snapshot), 149 (profile JSON), 152 (TABLE_ORDER source provisioning).
SQL Server 2016 / compatibility level 130.
Creates only approved object templates. It never executes SQL supplied by profile JSON.
*/
SET NOCOUNT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 51530,N'Migration 153 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 51531,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='016')
    THROW 51532,N'Phải chạy migration 016 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='149')
    THROW 51533,N'Phải chạy migration 149 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='152')
    THROW 51534,N'Phải chạy migration 152 trước.',1;
IF OBJECT_ID(N'dbo.FVN_IFSPHIEUGIAOHANG',N'U') IS NULL
    THROW 51535,N'Thiếu bảng mẫu dbo.FVN_IFSPHIEUGIAOHANG từ migration 016.',1;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(10),
    @OrderSource varchar(20),
    @DeliveryConfigJson nvarchar(max),
    @Actor nvarchar(128),
    @Provision bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @Actor=LTRIM(RTRIM(ISNULL(@Actor,N'')));

    IF @SiteCode=N'' OR @CustomerNo=N'' OR @Actor=N'' OR ISJSON(@DeliveryConfigJson)<>1
        THROW 51536,N'Thiếu Site/Customer/Actor hoặc JSON không hợp lệ.',1;
    IF @DeliveryMode NOT IN('MP','SP') OR @OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
        THROW 51537,N'DeliveryMode hoặc OrderSource không hợp lệ.',1;
    IF NOT EXISTS
       (SELECT 1 FROM MES.FVN_DeliveryCustomerProfile
        WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
          AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource AND IsActive=1)
        THROW 51538,N'Delivery Profile không tồn tại hoặc đã ngừng hoạt động.',1;
    IF OBJECT_ID(N'MES.usp_FVN_DeliveryOrderSource_EnsureTable',N'P') IS NULL
        THROW 51539,N'Thiếu migration 152: procedure tạo bảng nguồn đơn hàng.',1;

    DECLARE @Delivery nvarchar(max)=JSON_QUERY(@DeliveryConfigJson,N'$.Delivery');
    IF @Delivery IS NULL
        THROW 51540,N'JSON phải có object Delivery.',1;

    DECLARE @Objects table
    (
        Seq int IDENTITY(1,1) PRIMARY KEY,
        ConfigKey sysname NOT NULL,
        ObjectName sysname NULL,
        ObjectKind varchar(10) NOT NULL,
        IsRequired bit NOT NULL
    );

    IF EXISTS
    (
        SELECT 1
        FROM OPENJSON(@Delivery)
        WHERE [key] IN
        (
            N'TmpTable',N'IfsTable',N'DocQRTable',
            N'TmpTableSP',N'IfsTableSP',N'DocQRTableSP',
            N'TmpTableGiaoDB',N'IfsTableGiaoDB',N'DocQRTableGiaoDB'
        )
          AND [type]<>1
    )
        THROW 51555,N'Tên object trong Delivery phải là chuỗi JSON.',1;

    -- SQL Server 2016 requires a literal JSON path for JSON_VALUE.
    -- Resolve configured keys through OPENJSON instead of concatenating a path.
    INSERT @Objects(ConfigKey,ObjectName,ObjectKind,IsRequired)
    SELECT v.ConfigKey, NULLIF(LTRIM(RTRIM(j.[value])),N''),
           v.ObjectKind,v.IsRequired
    FROM (VALUES
        (N'TmpTable','TMP',1),(N'IfsTable','IFS',1),(N'DocQRTable','QR',1),
        (N'TmpTableSP','TMP',0),(N'IfsTableSP','IFS',0),(N'DocQRTableSP','QR',0),
        (N'TmpTableGiaoDB','TMP',0),(N'IfsTableGiaoDB','IFS',0),(N'DocQRTableGiaoDB','QR',0)
    ) v(ConfigKey,ObjectKind,IsRequired)
    LEFT JOIN OPENJSON(@Delivery) j
      ON j.[key]=v.ConfigKey AND j.[type]=1;

    UPDATE @Objects
       SET ObjectName=CASE WHEN ObjectName IS NULL AND IsRequired=1 THEN N'' ELSE ObjectName END;

    IF EXISTS(SELECT 1 FROM @Objects WHERE IsRequired=1 AND ObjectName=N'')
        THROW 51541,N'Thiếu một trong các tên bắt buộc: TmpTable, IfsTable, DocQRTable.',1;
    IF EXISTS
    (
        SELECT 1 FROM @Objects
        WHERE NULLIF(ObjectName,N'') IS NOT NULL
          AND (LEN(ObjectName)>128 OR ObjectName LIKE N'%[^A-Za-z0-9_]%'
               OR LEFT(ObjectName,1) LIKE N'[0-9]')
    )
        THROW 51542,N'Tên bảng profile không hợp lệ. Chỉ cho phép chữ, số, dấu gạch dưới; ký tự đầu không là số.',1;

    DECLARE @Results table
    (
        ConfigKey sysname NOT NULL,
        FullObjectName nvarchar(261) NOT NULL,
        ObjectKind varchar(20) NOT NULL,
        ProvisionStatus varchar(30) NOT NULL,
        Details nvarchar(500) NULL
    );

    DECLARE @Key sysname,@Name sysname,@Kind varchar(10),@Required bit,
            @Full nvarchar(261),@Sql nvarchar(max),@WasCreated bit;
    DECLARE object_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT ConfigKey,ObjectName,ObjectKind,IsRequired
        FROM @Objects
        WHERE NULLIF(ObjectName,N'') IS NOT NULL
        ORDER BY Seq;
    OPEN object_cursor;
    FETCH NEXT FROM object_cursor INTO @Key,@Name,@Kind,@Required;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Full=N'dbo.'+QUOTENAME(@Name);
        SET @WasCreated=0;
        IF OBJECT_ID(@Full) IS NOT NULL AND OBJECT_ID(@Full,N'U') IS NULL
            THROW 51543,N'Object cùng tên đã tồn tại nhưng không phải user table trong dbo.',1;

        IF OBJECT_ID(@Full,N'U') IS NULL
        BEGIN
            IF @Provision=0
                THROW 51550,N'Thiếu bảng được khai báo trong Delivery Profile. Hãy dùng KIỂM TRA / DỰNG OBJECT tại màn hình quản trị profile.',1;
            IF @Kind='TMP'
            BEGIN
                SET @Sql=N'CREATE TABLE '+@Full+N'(
                    STT int NULL, CUA nvarchar(100) NULL, TRUYEN nvarchar(100) NULL,
                    MAHANG nvarchar(100) NULL, TENHANG nvarchar(200) NULL, LOT nvarchar(500) NULL,
                    DV nvarchar(50) NULL, SOLUONG int NULL, NGAYGIAO smalldatetime NULL,
                    GEAR nvarchar(100) NULL, GIOGIAO nvarchar(100) NULL, STATUS nvarchar(50) NULL,
                    TTPHIEU nvarchar(100) NULL, NHAMAY nvarchar(120) NULL, ADDNM int NULL,
                    HOP int NULL, STATUSDOC nvarchar(50) NULL, Note nvarchar(500) NULL,
                    PO_NO nvarchar(400) NULL, PO_ITEM nvarchar(400) NULL, TGLUU rowversion NOT NULL);';
            END
            ELSE IF @Kind='IFS'
            BEGIN
                SET @Sql=N'SELECT TOP(0) * INTO '+@Full+N' FROM dbo.FVN_IFSPHIEUGIAOHANG;';
            END
            ELSE IF @Kind='QR'
            BEGIN
                SET @Sql=N'CREATE TABLE '+@Full+N'(
                    LOTFCC nvarchar(500) NULL, MAHANGFCC nvarchar(60) NULL, SLTEMFCC smallint NULL,
                    LOTHVN nvarchar(500) NULL, MAHANGHVN nvarchar(60) NULL, SLTEMHVN smallint NULL,
                    STATUS smallint NULL, MAFCC nvarchar(50) NULL, STT smallint NULL,
                    KETQUA nvarchar(30) NULL, CUA nvarchar(10) NULL, TRUYEN nvarchar(50) NULL,
                    GIO nvarchar(50) NULL, STTBAN int NULL, SUALOTHVN nchar(30) NULL,
                    TGLUU rowversion NOT NULL, FindTem nvarchar(50) NULL);';
            END;
            EXEC sys.sp_executesql @Sql;
            SET @WasCreated=1;
        END;

        IF @Kind='TMP' AND EXISTS
        (
            SELECT c.name FROM (VALUES
                (N'STT'),(N'CUA'),(N'TRUYEN'),(N'MAHANG'),(N'TENHANG'),(N'LOT'),
                (N'DV'),(N'SOLUONG'),(N'NGAYGIAO'),(N'GIOGIAO'),(N'STATUS'),
                (N'TTPHIEU'),(N'NHAMAY'),(N'ADDNM'),(N'HOP'),(N'STATUSDOC'),
                (N'Note'),(N'PO_NO'),(N'PO_ITEM')
            ) c(name)
            LEFT JOIN sys.columns sc ON sc.object_id=OBJECT_ID(@Full) AND sc.name=c.name
            WHERE sc.column_id IS NULL
        )
            THROW 51544,N'Bảng TMP đã tồn tại nhưng thiếu cột schema chuẩn; không tự ALTER bảng có dữ liệu.',1;

        IF @Kind='IFS' AND EXISTS
        (
            SELECT c.name FROM (VALUES
                (N'STT'),(N'CUA'),(N'TRUYEN'),(N'MAHANG'),(N'TENHANG'),
                (N'SOLUONG'),(N'NGAYGIAO'),(N'GIOGIAO'),(N'GIOGIAOFCC'),
                (N'NHAMAY'),(N'ADDNM'),(N'LOT'),(N'STATUS'),(N'STATUSDOC'),
                (N'PO_NO'),(N'PO_ITEM')
            ) c(name)
            LEFT JOIN sys.columns sc ON sc.object_id=OBJECT_ID(@Full) AND sc.name=c.name
            WHERE sc.column_id IS NULL
        )
            THROW 51549,N'Bảng snapshot IFS đã tồn tại nhưng thiếu cột dữ liệu giao hàng chuẩn.',1;

        IF @Kind='QR' AND EXISTS
        (
            SELECT c.name FROM (VALUES
                (N'LOTFCC'),(N'MAHANGFCC'),(N'SLTEMFCC'),(N'LOTHVN'),(N'MAHANGHVN'),
                (N'SLTEMHVN'),(N'STATUS'),(N'MAFCC'),(N'STT'),(N'KETQUA'),(N'CUA'),
                (N'TRUYEN'),(N'GIO'),(N'STTBAN'),(N'SUALOTHVN'),(N'TGLUU'),(N'FindTem')
            ) c(name)
            LEFT JOIN sys.columns sc ON sc.object_id=OBJECT_ID(@Full) AND sc.name=c.name
            WHERE sc.column_id IS NULL
        )
            THROW 51545,N'Bảng DOCQR đã tồn tại nhưng thiếu cột schema chuẩn; không tự ALTER bảng có dữ liệu.',1;

        INSERT @Results VALUES(@Key,@Full,@Kind,
            CASE WHEN @WasCreated=1 THEN 'CREATED' ELSE 'EXISTS_VALIDATED' END,
            N'Object đã sẵn sàng theo schema được MES phê duyệt.');
        FETCH NEXT FROM object_cursor INTO @Key,@Name,@Kind,@Required;
    END;
    CLOSE object_cursor;
    DEALLOCATE object_cursor;

    DECLARE @OrderTable sysname=NULLIF(LTRIM(RTRIM(JSON_VALUE(@Delivery,N'$.OrderTable'))),N'');
    DECLARE @SpecialOrderTable sysname=NULLIF(LTRIM(RTRIM(JSON_VALUE(@Delivery,N'$.OrderTableGiaoDacBiet'))),N'');
    DECLARE @OrderSourceResult table
    (
        FullTableName nvarchar(261),Result nvarchar(50),Message nvarchar(500),ProvisionedBy nvarchar(128)
    );
    IF @OrderSource='TABLE_ORDER'
    BEGIN
        IF @OrderTable IS NULL
            THROW 51546,N'OrderSource=TABLE_ORDER nhưng Delivery.OrderTable chưa khai báo.',1;
        IF @Provision=1
            INSERT @OrderSourceResult
                EXEC MES.usp_FVN_DeliveryOrderSource_EnsureTable @TableName=@OrderTable,@Actor=@Actor;
        ELSE
        BEGIN
            IF OBJECT_ID(N'dbo.'+QUOTENAME(@OrderTable),N'U') IS NULL
                THROW 51551,N'Thiếu Delivery.OrderTable. Hãy chạy provisioning profile trước khi mở phiếu.',1;
            IF EXISTS(SELECT required.ColumnName FROM (VALUES
                    (N'Oder_no'),(N'NgayGiao'),(N'CUA'),(N'Part_no'),(N'Part_name'),
                    (N'Slgiao'),(N'QCDG'),(N'Gear')
                ) required(ColumnName)
                LEFT JOIN sys.columns c ON c.object_id=OBJECT_ID(N'dbo.'+QUOTENAME(@OrderTable)) AND c.name=required.ColumnName
                WHERE c.column_id IS NULL)
                THROW 51552,N'Delivery.OrderTable thiếu cột schema nguồn đơn hàng chuẩn.',1;
        END;
        INSERT @Results VALUES(N'OrderTable',N'dbo.'+QUOTENAME(@OrderTable),'ORDER',
            CASE WHEN @Provision=1 THEN 'CREATED_OR_VALIDATED' ELSE 'EXISTS_VALIDATED' END,
            N'Bảng nguồn TABLE_ORDER đã được kiểm tra; cần nhập dữ liệu PO.');
    END;
    IF @SpecialOrderTable IS NOT NULL
    BEGIN
        IF @Provision=1
            INSERT @OrderSourceResult
                EXEC MES.usp_FVN_DeliveryOrderSource_EnsureTable @TableName=@SpecialOrderTable,@Actor=@Actor;
        ELSE
        BEGIN
            IF OBJECT_ID(N'dbo.'+QUOTENAME(@SpecialOrderTable),N'U') IS NULL
                THROW 51553,N'Thiếu Delivery.OrderTableGiaoDacBiet. Hãy chạy provisioning profile trước khi mở phiếu.',1;
            IF EXISTS(SELECT required.ColumnName FROM (VALUES
                    (N'Oder_no'),(N'NgayGiao'),(N'CUA'),(N'Part_no'),(N'Part_name'),
                    (N'Slgiao'),(N'QCDG'),(N'Gear')
                ) required(ColumnName)
                LEFT JOIN sys.columns c ON c.object_id=OBJECT_ID(N'dbo.'+QUOTENAME(@SpecialOrderTable)) AND c.name=required.ColumnName
                WHERE c.column_id IS NULL)
                THROW 51554,N'Delivery.OrderTableGiaoDacBiet thiếu cột schema nguồn đơn hàng chuẩn.',1;
        END;
        INSERT @Results VALUES(N'OrderTableGiaoDacBiet',N'dbo.'+QUOTENAME(@SpecialOrderTable),'ORDER',
            CASE WHEN @Provision=1 THEN 'CREATED_OR_VALIDATED' ELSE 'EXISTS_VALIDATED' END,
            N'Bảng nguồn giao đặc biệt đã được kiểm tra; cần nhập dữ liệu PO.');
    END;

    DECLARE @GearColumn sysname=NULLIF(LTRIM(RTRIM(JSON_VALUE(@Delivery,N'$.GearHistoryColumn'))),N'');
    IF @GearColumn IS NOT NULL
    BEGIN
        IF LEN(@GearColumn)>128 OR @GearColumn LIKE N'%[^A-Za-z0-9_]%'
            THROW 51547,N'GearHistoryColumn không hợp lệ.',1;
        IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG',N'U') IS NULL
           OR NOT EXISTS(SELECT 1 FROM sys.columns
                         WHERE object_id=OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG')
                           AND name=@GearColumn)
            THROW 51548,N'GearHistoryColumn chưa tồn tại trong dbo.FVN_LUUPHIEUGIAOHANG. Không tự thêm cột lịch sử vào bảng nghiệp vụ.',1;
        INSERT @Results VALUES(N'GearHistoryColumn',N'dbo.FVN_LUUPHIEUGIAOHANG.'+QUOTENAME(@GearColumn),
            'COLUMN','EXISTS_VALIDATED',N'Cột lịch sử Gear đã được xác nhận.');
    END;

    DECLARE @ViewPrefix sysname=NULLIF(LTRIM(RTRIM(JSON_VALUE(@Delivery,N'$.ViewTablePrefix'))),N'');
    IF @ViewPrefix IS NOT NULL
        INSERT @Results VALUES(N'ViewTablePrefix',N'(prefix) '+@ViewPrefix,'LEGACY','DEPRECATED',
            N'Prefix bảng snapshot theo máy đã nghỉ; runtime MES dùng DeliverySession read model. Không tạo bảng hostname.');

    SELECT ConfigKey,FullObjectName,ObjectKind,ProvisionStatus,Details
    FROM @Results ORDER BY ConfigKey;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='153')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('153',N'Provision and validate all configured Delivery Profile objects');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='153';
GO
