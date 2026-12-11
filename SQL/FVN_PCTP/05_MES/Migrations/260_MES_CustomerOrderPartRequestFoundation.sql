/*
 Migration 260: customer-order PART replenishment request foundation.
 - Keeps customer-order requests separate from production ComponentRequest.
 - Creates one idempotent request line per uploaded OrderTable row (SourceRowId).
 - Requires an explicit Site + Customer + Part mapping to an active FG slot.
 - The mapping is the controlled declaration that the part is supplied by 20-PART.
 - This migration does NOT post stock. PART issue/QR transfer and shipment posting
   are separate stages; canonical inventory remains the only quantity ledger.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER.
 Apply after 259. Do not infer destination from customer code or part number.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62000,N'Migration 260 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 62001,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='259')
    THROW 62002,N'Cần áp dụng migration 259 trước migration 260.',1;
IF OBJECT_ID(N'IFS.FVN_Customer',N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot',N'U') IS NULL
    THROW 62003,N'Thiếu IFS Customer/InventoryPart hoặc mapping Slot/Area.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_CustomerOrderPartSupplyRule',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_CustomerOrderPartSupplyRule
        (
            RuleId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartSupplyRule PRIMARY KEY,
            SiteCode nvarchar(30) NOT NULL,
            CustomerNo nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            SourceAreaCode varchar(12) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRule_Area DEFAULT('PART'),
            DestinationSlotId int NOT NULL,
            IsActive bit NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRule_Active DEFAULT(1),
            EffectiveFrom date NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRule_From DEFAULT(CONVERT(date,SYSUTCDATETIME())),
            EffectiveTo date NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRule_Created DEFAULT(SYSUTCDATETIME()),
            CreatedBy nvarchar(100) NOT NULL,
            UpdatedAtUtc datetime2(3) NULL,
            UpdatedBy nvarchar(100) NULL,
            CONSTRAINT UQ_FVN_CustomerOrderPartRule UNIQUE(SiteCode,CustomerNo,PartNo),
            CONSTRAINT CK_FVN_CustomerOrderPartRule_Area CHECK(SourceAreaCode='PART'),
            CONSTRAINT CK_FVN_CustomerOrderPartRule_Dates CHECK(EffectiveTo IS NULL OR EffectiveTo>=EffectiveFrom)
        );
    END;

    IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequest',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_CustomerOrderPartRequest
        (
            RequestId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartRequest PRIMARY KEY,
            RequestNo nvarchar(50) NOT NULL,
            SiteCode nvarchar(30) NOT NULL,
            CustomerNo nvarchar(30) NOT NULL,
            SourceTableName sysname NOT NULL,
            SourceRowId bigint NOT NULL,
            OrderNo nvarchar(100) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            RequestedQty decimal(19,6) NOT NULL,
            SourceAreaCode varchar(12) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRequest_Area DEFAULT('PART'),
            DestinationSlotId int NOT NULL,
            Status varchar(20) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRequest_Status DEFAULT('REQUESTED'),
            IdempotencyKey nvarchar(180) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartRequest_Created DEFAULT(SYSUTCDATETIME()),
            CreatedBy nvarchar(100) NOT NULL,
            ClosedAtUtc datetime2(3) NULL,
            CONSTRAINT UQ_FVN_CustomerOrderPartRequest_No UNIQUE(RequestNo),
            CONSTRAINT UQ_FVN_CustomerOrderPartRequest_Source UNIQUE(SiteCode,CustomerNo,SourceTableName,SourceRowId),
            CONSTRAINT UQ_FVN_CustomerOrderPartRequest_Idempotency UNIQUE(IdempotencyKey),
            CONSTRAINT CK_FVN_CustomerOrderPartRequest_Qty CHECK(RequestedQty>0),
            CONSTRAINT CK_FVN_CustomerOrderPartRequest_Area CHECK(SourceAreaCode='PART'),
            CONSTRAINT CK_FVN_CustomerOrderPartRequest_Status CHECK(Status IN('REQUESTED','PARTIAL','ISSUED','CANCELLED'))
        );
        CREATE INDEX IX_FVN_CustomerOrderPartRequest_Open
            ON MES.FVN_CustomerOrderPartRequest(SiteCode,Status,CustomerNo,PartNo)
            INCLUDE(RequestNo,RequestedQty,DestinationSlotId,CreatedAtUtc);
    END;

    IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSupplyRule_Save',N'P') IS NULL
        EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSupplyRule_Save AS BEGIN SET NOCOUNT ON; END;');
    IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P') IS NULL
        EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Import AS BEGIN SET NOCOUNT ON; END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSupplyRule_Save
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@PartNo nvarchar(100),
    @DestinationSlotId int,@IsActive bit,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @SiteCode=N'' OR @CustomerNo IS NULL OR @PartNo IS NULL OR @DestinationSlotId<=0 OR @ActorCode IS NULL
        THROW 62010,N'Site, Customer, Part, FG destination Slot và Actor là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo)
        THROW 62011,N'Customer chưa có trong IFS Customer master.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 62012,N'Part chưa có trong IFS InventoryPart của Site.',1;
    IF (SELECT COUNT(*) FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@DestinationSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG')<>1
        THROW 62013,N'Destination phải là đúng một Slot đang hoạt động thuộc khu FG của Site.',1;

    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSupplyRule WITH(UPDLOCK,HOLDLOCK)
              WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo)
        UPDATE MES.FVN_CustomerOrderPartSupplyRule
           SET DestinationSlotId=@DestinationSlotId,IsActive=@IsActive,
               EffectiveFrom=CONVERT(date,SYSUTCDATETIME()),EffectiveTo=NULL,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
         WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
    ELSE
        INSERT MES.FVN_CustomerOrderPartSupplyRule
            (SiteCode,CustomerNo,PartNo,DestinationSlotId,IsActive,CreatedBy)
        VALUES(@SiteCode,@CustomerNo,@PartNo,@DestinationSlotId,@IsActive,@ActorCode);
    COMMIT TRANSACTION;
    SELECT * FROM MES.FVN_CustomerOrderPartSupplyRule
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
END;
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Import
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@OrderTableName sysname,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @OrderTableName=NULLIF(LTRIM(RTRIM(ISNULL(@OrderTableName,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @SiteCode=N'' OR @CustomerNo IS NULL OR @OrderTableName IS NULL OR @ActorCode IS NULL
        THROW 62020,N'Site, Customer, OrderTable và Actor là bắt buộc.',1;
    IF @OrderTableName LIKE N'%[^A-Za-z0-9_]%' OR LEFT(@OrderTableName,1) LIKE N'[0-9]'
        THROW 62021,N'Tên OrderTable không hợp lệ.',1;
    IF OBJECT_ID(N'dbo.'+QUOTENAME(@OrderTableName),N'U') IS NULL
        THROW 62022,N'Không tìm thấy bảng đơn hàng dbo được cấu hình.',1;
    DECLARE @ObjectId int=OBJECT_ID(N'dbo.'+QUOTENAME(@OrderTableName),N'U');
    IF EXISTS(SELECT v.ColumnName FROM (VALUES(N'SourceRowId'),(N'Oder_no'),(N'Part_no'),(N'Slgiao')) v(ColumnName)
              LEFT JOIN sys.columns c ON c.object_id=@ObjectId AND c.name=v.ColumnName
              WHERE c.column_id IS NULL)
        THROW 62023,N'OrderTable phải theo contract migration 152: SourceRowId, Oder_no, Part_no, Slgiao.',1;

    CREATE TABLE #OrderRows
    (
        SourceRowId bigint NOT NULL PRIMARY KEY,
        OrderNo nvarchar(100) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        Qty decimal(19,6) NOT NULL
    );
    DECLARE @sql nvarchar(max)=N'
        INSERT #OrderRows(SourceRowId,OrderNo,PartNo,Qty)
        SELECT SourceRowId,CONVERT(nvarchar(100),Oder_no),
               LTRIM(RTRIM(CONVERT(nvarchar(100),Part_no))),
               TRY_CONVERT(decimal(19,6),Slgiao)
        FROM dbo.'+QUOTENAME(@OrderTableName)+N'
        WHERE NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),Part_no))),N'''') IS NOT NULL;';
    EXEC sys.sp_executesql @sql;
    IF EXISTS(SELECT 1 FROM #OrderRows WHERE Qty IS NULL OR Qty<=0 OR NULLIF(LTRIM(RTRIM(OrderNo)),N'') IS NULL)
        THROW 62024,N'OrderTable có OrderNo hoặc Slgiao không hợp lệ; không tạo yêu cầu một phần.',1;

    DECLARE @Created int=0;
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT MES.FVN_CustomerOrderPartRequest
            (RequestNo,SiteCode,CustomerNo,SourceTableName,SourceRowId,OrderNo,PartNo,RequestedQty,
             DestinationSlotId,IdempotencyKey,CreatedBy)
        SELECT N'CORQ-'+CONVERT(nvarchar(12),NEXT VALUE FOR MES.FVN_CustomerOrderPartRequestNoSeq),
               @SiteCode,@CustomerNo,@OrderTableName,o.SourceRowId,o.OrderNo,o.PartNo,o.Qty,
               r.DestinationSlotId,
               CONVERT(nvarchar(64),HASHBYTES('SHA2_256',CONVERT(varbinary(max),N'CUSTOMER_ORDER|'+@SiteCode+N'|'+@CustomerNo+N'|'+@OrderTableName+N'|'+CONVERT(nvarchar(30),o.SourceRowId))),2),
               @ActorCode
        FROM #OrderRows o
        JOIN MES.FVN_CustomerOrderPartSupplyRule r
          ON r.SiteCode=@SiteCode AND r.CustomerNo=@CustomerNo AND r.PartNo=o.PartNo
         AND r.SourceAreaCode='PART' AND r.IsActive=1
         AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
         AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME()))
        WHERE NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_CustomerOrderPartRequest q WITH(UPDLOCK,HOLDLOCK)
            WHERE q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
              AND q.SourceTableName=@OrderTableName AND q.SourceRowId=o.SourceRowId
        );
        SET @Created=@@ROWCOUNT;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
    SELECT @Created AS CreatedRequestCount,
           (SELECT COUNT(*) FROM #OrderRows) AS SourceRowCount,
           (SELECT COUNT(*) FROM #OrderRows o
            WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSupplyRule r
              WHERE r.SiteCode=@SiteCode AND r.CustomerNo=@CustomerNo AND r.PartNo=o.PartNo
                AND r.SourceAreaCode='PART' AND r.IsActive=1
                AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
                AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME())))
           ) AS UnmappedPartRowCount,
           N'Không tự tạo request cho Part chưa có rule PART → FG tường minh.' AS MappingPolicy;
END;
GO
/* Sequence is created separately so re-running this migration never resets numbering. */
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestNoSeq',N'SO') IS NULL
    EXEC(N'CREATE SEQUENCE MES.FVN_CustomerOrderPartRequestNoSeq AS bigint START WITH 1 INCREMENT BY 1;');
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='260')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('260',N'Customer order PART request foundation with explicit FG routing');
GO
