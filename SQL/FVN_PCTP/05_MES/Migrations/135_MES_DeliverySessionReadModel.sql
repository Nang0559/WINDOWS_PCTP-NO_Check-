/*
 Migration 135: durable delivery session and canonical read model.
 Prerequisite: 134. Non-destructive foundation for replacing per-host TMP snapshots.
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58200,N'Migration 135 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58201,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='134')
    THROW 58202,N'Phải chạy migration 134 trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    RETURN;
GO

IF OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DeliverySession
    (
        DeliverySessionId uniqueidentifier NOT NULL
            CONSTRAINT DF_FVN_DeliverySession_Id DEFAULT NEWSEQUENTIALID(),
        SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(30) NOT NULL,
        DeliveryKind varchar(20) NOT NULL,
        OrderSource varchar(20) NOT NULL,
        SessionDate date NOT NULL,
        DeliveryHour nvarchar(100) NULL,
        SessionStatus varchar(20) NOT NULL
            CONSTRAINT DF_FVN_DeliverySession_Status DEFAULT('OPEN'),
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_DeliverySession_CreatedAt DEFAULT SYSUTCDATETIME(),
        ClosedBy nvarchar(128) NULL,
        ClosedAtUtc datetime2(3) NULL,
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_DeliverySession PRIMARY KEY(DeliverySessionId),
        CONSTRAINT CK_FVN_DeliverySession_Kind CHECK(DeliveryKind IN('NORMAL','SP','DB','CUSTOMER')),
        CONSTRAINT CK_FVN_DeliverySession_Source CHECK(OrderSource IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')),
        CONSTRAINT CK_FVN_DeliverySession_Status CHECK(SessionStatus IN('OPEN','PREPARING','CONFIRMED','CLOSED','CANCELLED')),
        CONSTRAINT FK_FVN_DeliverySession_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
    CREATE INDEX IX_FVN_DeliverySession_Scope
      ON MES.FVN_DeliverySession(SiteCode,CustomerNo,SessionDate,SessionStatus)
      INCLUDE(DeliveryKind,OrderSource,DeliveryHour,CreatedAtUtc);
END;
GO

IF OBJECT_ID(N'MES.FVN_DeliverySessionLine',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DeliverySessionLine
    (
        DeliverySessionLineId bigint IDENTITY(1,1) NOT NULL,
        DeliverySessionId uniqueidentifier NOT NULL,
        SourceLineKey nvarchar(150) NOT NULL,
        CustomerPartNo nvarchar(100) NOT NULL,
        CatalogNo nvarchar(100) NULL,
        FactoryPartNo nvarchar(100) NULL,
        Description nvarchar(300) NULL,
        Uom nvarchar(20) NULL,
        RequiredQty decimal(19,6) NOT NULL,
        AllocatedQty decimal(19,6) NOT NULL
            CONSTRAINT DF_FVN_DeliverySessionLine_Allocated DEFAULT(0),
        ShippedQty decimal(19,6) NOT NULL
            CONSTRAINT DF_FVN_DeliverySessionLine_Shipped DEFAULT(0),
        DueAt datetime2(3) NULL,
        LineStatus varchar(20) NOT NULL
            CONSTRAINT DF_FVN_DeliverySessionLine_Status DEFAULT('OPEN'),
        SourcePayload nvarchar(max) NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_DeliverySessionLine_CreatedAt DEFAULT SYSUTCDATETIME(),
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_DeliverySessionLine PRIMARY KEY(DeliverySessionLineId),
        CONSTRAINT FK_FVN_DeliverySessionLine_Session FOREIGN KEY(DeliverySessionId)
            REFERENCES MES.FVN_DeliverySession(DeliverySessionId),
        CONSTRAINT UQ_FVN_DeliverySessionLine_Source UNIQUE(DeliverySessionId,SourceLineKey),
        CONSTRAINT CK_FVN_DeliverySessionLine_Qty CHECK
            (RequiredQty>=0 AND AllocatedQty>=0 AND ShippedQty>=0 AND ShippedQty<=RequiredQty),
        CONSTRAINT CK_FVN_DeliverySessionLine_Status CHECK(LineStatus IN('OPEN','ALLOCATED','PARTIAL','SHIPPED','CANCELLED'))
    );
    CREATE INDEX IX_FVN_DeliverySessionLine_Read
      ON MES.FVN_DeliverySessionLine(DeliverySessionId,LineStatus,DeliverySessionLineId)
      INCLUDE(CustomerPartNo,CatalogNo,FactoryPartNo,RequiredQty,AllocatedQty,ShippedQty,DueAt);
END;
GO

IF TYPE_ID(N'MES.FVN_DeliverySessionLineInput') IS NULL
    EXEC(N'CREATE TYPE MES.FVN_DeliverySessionLineInput AS TABLE
    (
        SourceLineKey nvarchar(150) NOT NULL,
        CustomerPartNo nvarchar(100) NOT NULL,
        CatalogNo nvarchar(100) NULL,
        FactoryPartNo nvarchar(100) NULL,
        Description nvarchar(300) NULL,
        Uom nvarchar(20) NULL,
        RequiredQty decimal(19,6) NOT NULL,
        DueAt datetime2(3) NULL,
        SourcePayload nvarchar(max) NULL
    );');
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_Create',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliverySession_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_Create
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryKind varchar(20),
    @OrderSource varchar(20),
    @SessionDate date,
    @CreatedBy nvarchar(128),
    @DeliveryHour nvarchar(100)=NULL,
    @DeliverySessionId uniqueidentifier OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @CreatedBy=LTRIM(RTRIM(ISNULL(@CreatedBy,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @CreatedBy=N'' OR @SessionDate IS NULL
        THROW 58203,N'Thiếu Site, khách hàng, ngày giao hoặc người tạo phiên.',1;
    IF @DeliveryKind NOT IN('NORMAL','SP','DB','CUSTOMER')
        THROW 58204,N'DeliveryKind không hợp lệ.',1;
    IF @OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
        THROW 58205,N'OrderSource không hợp lệ.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 58206,N'Site không hoạt động.',1;

    SET @DeliverySessionId=NEWID();
    INSERT MES.FVN_DeliverySession
      (DeliverySessionId,SiteCode,CustomerNo,DeliveryKind,OrderSource,SessionDate,DeliveryHour,CreatedBy)
    VALUES
      (@DeliverySessionId,@SiteCode,@CustomerNo,@DeliveryKind,@OrderSource,@SessionDate,NULLIF(@DeliveryHour,N''),@CreatedBy);
    SELECT @DeliverySessionId AS DeliverySessionId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_ReplaceLines',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliverySession_ReplaceLines AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_ReplaceLines
    @DeliverySessionId uniqueidentifier,
    @Lines MES.FVN_DeliverySessionLineInput READONLY,
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 58207,N'Thiếu DeliverySessionId hoặc Actor.',1;
    BEGIN TRANSACTION;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
                  WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='OPEN')
        THROW 58208,N'Phiên không tồn tại hoặc không còn mở để thay đơn.',1;
    IF EXISTS(SELECT 1 FROM @Lines WHERE NULLIF(LTRIM(RTRIM(SourceLineKey)),N'') IS NULL
              OR NULLIF(LTRIM(RTRIM(CustomerPartNo)),N'') IS NULL OR RequiredQty<0)
        THROW 58209,N'Dữ liệu dòng đơn không hợp lệ.',1;
    IF EXISTS(SELECT SourceLineKey FROM @Lines GROUP BY SourceLineKey HAVING COUNT(*)>1)
        THROW 58210,N'SourceLineKey bị trùng trong payload.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_DeliverySessionLine
              WHERE DeliverySessionId=@DeliverySessionId AND (AllocatedQty>0 OR ShippedQty>0))
        THROW 58211,N'Không thể thay dòng đơn sau khi đã phân bổ hoặc giao hàng.',1;

    DELETE MES.FVN_DeliverySessionLine WHERE DeliverySessionId=@DeliverySessionId;
    INSERT MES.FVN_DeliverySessionLine
      (DeliverySessionId,SourceLineKey,CustomerPartNo,CatalogNo,FactoryPartNo,Description,Uom,
       RequiredQty,DueAt,SourcePayload)
    SELECT @DeliverySessionId,SourceLineKey,CustomerPartNo,CatalogNo,FactoryPartNo,Description,Uom,
           RequiredQty,DueAt,SourcePayload
    FROM @Lines;
    COMMIT TRANSACTION;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_ReadModel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliverySession_ReadModel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_ReadModel
    @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliverySessionId IS NULL THROW 58212,N'DeliverySessionId bắt buộc.',1;
    SELECT s.DeliverySessionId,s.SiteCode,s.CustomerNo,s.DeliveryKind,s.OrderSource,
           s.SessionDate,s.DeliveryHour,s.SessionStatus,s.CreatedBy,s.CreatedAtUtc,
           l.DeliverySessionLineId,l.SourceLineKey,l.CustomerPartNo,l.CatalogNo,l.FactoryPartNo,
           l.Description,l.Uom,l.RequiredQty,l.AllocatedQty,l.ShippedQty,l.DueAt,l.LineStatus
    FROM MES.FVN_DeliverySession s
    LEFT JOIN MES.FVN_DeliverySessionLine l ON l.DeliverySessionId=s.DeliverySessionId
    WHERE s.DeliverySessionId=@DeliverySessionId
    ORDER BY l.DeliverySessionLineId;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('135',N'Durable delivery session and normalized session-line read model');
GO
