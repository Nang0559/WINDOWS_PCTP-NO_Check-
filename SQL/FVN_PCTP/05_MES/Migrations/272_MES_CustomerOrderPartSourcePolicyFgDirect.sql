/*
 Migration 272: tách "không lấy từ 20-PART" khỏi "quên khai rule PART -> FG".

 Trước đây mọi dòng đơn không có rule đều ra NO_RULE (cần người xử lý), kể cả hàng giao thẳng từ tồn FG.
 Migration này:
  1. Tạo MES.FVN_CustomerOrderPartSourcePolicy: mã sản xuất nào của khách được đánh dấu FG_DIRECT (giao từ tồn FG, không xuất PART).
  2. Tạo MES.usp_FVN_CustomerOrderPartSourcePolicy_Save (đánh dấu / bỏ đánh dấu).
  3. Vá MES.usp_FVN_CustomerOrderPartRequest_Import (đúng 2 đoạn, mỗi đoạn phải xuất hiện đúng 1 lần, nếu không THROW):
     dòng không có rule nhưng đã đánh dấu FG_DIRECT -> ResultCode 'FG_DIRECT' (thông tin, không cần xử lý, không tạo yêu cầu).
     Rule PART -> FG đang hiệu lực luôn thắng cờ FG_DIRECT.
 Cần 262 (procedure import). SQL Server 2016 RTM. Chưa chạy thử trên SQL Server.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62272,N'Migration 272 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='262')
    THROW 62273,N'Cần áp dụng migration 262 trước migration 272.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P') IS NULL
    THROW 62274,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Import.',1;
GO
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartSourcePolicy',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_CustomerOrderPartSourcePolicy
    (
        PolicyId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartSourcePolicy PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        SupplyMode varchar(12) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Mode DEFAULT('FG_DIRECT'),
        IsActive bit NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Active DEFAULT(1),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        UpdatedAtUtc datetime2(3) NULL,
        UpdatedBy nvarchar(100) NULL,
        CONSTRAINT UQ_FVN_CustomerOrderPartSourcePolicy UNIQUE(SiteCode,CustomerNo,PartNo),
        CONSTRAINT CK_FVN_CustomerOrderPartSourcePolicy_Mode CHECK(SupplyMode='FG_DIRECT')
    );
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSourcePolicy_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_Save AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_Save
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@PartNo nvarchar(100),@IsActive bit,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @SiteCode=N'' OR @CustomerNo IS NULL OR @PartNo IS NULL OR @ActorCode IS NULL
        THROW 62275,N'Site, Customer, Part và Actor là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo)
        THROW 62276,N'Customer chưa có trong IFS Customer master.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 62277,N'Part chưa có trong IFS InventoryPart của Site.',1;
    IF @IsActive=1 AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSupplyRule
                              WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo AND IsActive=1)
        THROW 62278,N'Mã này đang có rule PART -> FG hiệu lực; tắt rule trước khi đánh dấu giao từ tồn FG.',1;

    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy WITH(UPDLOCK,HOLDLOCK)
              WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo)
        UPDATE MES.FVN_CustomerOrderPartSourcePolicy
           SET IsActive=@IsActive,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
         WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
    ELSE
        INSERT MES.FVN_CustomerOrderPartSourcePolicy(SiteCode,CustomerNo,PartNo,IsActive,CreatedBy)
        VALUES(@SiteCode,@CustomerNo,@PartNo,@IsActive,@ActorCode);
    COMMIT TRANSACTION;

    SELECT SiteCode,CustomerNo,PartNo,SupplyMode,IsActive
    FROM MES.FVN_CustomerOrderPartSourcePolicy
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSourcePolicy_List',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_List AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_List
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30)=NULL,@PartNo nvarchar(100)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.CustomerNo,p.PartNo,p.SupplyMode,p.IsActive,p.UpdatedBy,p.UpdatedAtUtc
    FROM MES.FVN_CustomerOrderPartSourcePolicy p
    WHERE p.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode)))
      AND (NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL OR p.CustomerNo LIKE N'%'+LTRIM(RTRIM(@CustomerNo))+N'%')
      AND (NULLIF(LTRIM(RTRIM(@PartNo)),N'') IS NULL OR p.PartNo LIKE N'%'+LTRIM(RTRIM(@PartNo))+N'%')
    ORDER BY p.CustomerNo,p.PartNo;
END;
GO
/* Vá procedure import: đúng 2 đoạn, mỗi đoạn đúng 1 lần. */
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P'));
    DECLARE @Msg nvarchar(400),@At int;
    IF CHARINDEX(N'FVN_CustomerOrderPartSourcePolicy',@Def)=0
    BEGIN
        DECLARE @P TABLE(Id int IDENTITY(1,1),OldText nvarchar(400),NewText nvarchar(1500));
        INSERT @P(OldText,NewText) VALUES
        (N'WHEN DestinationSlotId IS NULL THEN ''NO_RULE''',
         N'WHEN DestinationSlotId IS NULL AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy sp WHERE sp.SiteCode=@SiteCode AND sp.CustomerNo=@CustomerNo AND sp.PartNo=StockPartNo AND sp.IsActive=1 AND sp.SupplyMode=''FG_DIRECT'') THEN ''FG_DIRECT''
               WHEN DestinationSlotId IS NULL THEN ''NO_RULE'''),
        (N'WHEN DestinationSlotId IS NULL THEN N''Chưa thuộc luồng 20-PART / chưa khai kho FG đích cho mã sản xuất này.''',
         N'WHEN DestinationSlotId IS NULL AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy sp WHERE sp.SiteCode=@SiteCode AND sp.CustomerNo=@CustomerNo AND sp.PartNo=StockPartNo AND sp.IsActive=1 AND sp.SupplyMode=''FG_DIRECT'') THEN N''Giao từ tồn FG (đã đánh dấu FG_DIRECT); không xuất từ 20-PART.''
               WHEN DestinationSlotId IS NULL THEN N''Chưa khai rule PART -> FG cho mã sản xuất này (hoặc đánh dấu "giao từ tồn FG" nếu không lấy từ 20-PART).''');
        DECLARE @Id int=0,@Old nvarchar(400),@New nvarchar(1500);
        WHILE 1=1
        BEGIN
            SELECT TOP(1) @Id=Id,@Old=OldText,@New=NewText FROM @P WHERE Id>@Id ORDER BY Id;
            IF @@ROWCOUNT=0 BREAK;
            IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
            BEGIN SET @Msg=CONCAT(N'usp_FVN_CustomerOrderPartRequest_Import không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 62279,@Msg,1; END;
            SET @Def=REPLACE(@Def,@Old,@New);
        END;
        SET @At=CHARINDEX(N'CREATE',@Def);
        IF @At>0 AND SUBSTRING(@Def,@At,40) LIKE N'CREATE%PROC%' SET @Def=STUFF(@Def,@At,6,N'ALTER');
        ELSE THROW 62280,N'Không chuyển được procedure import sang ALTER.',1;
        EXEC sys.sp_executesql @Def;
    END;
    IF CHARINDEX(N'FG_DIRECT',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P')))=0
        THROW 62281,N'Post-check thất bại: procedure import chưa có FG_DIRECT.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='272')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('272',N'Customer order PART source policy: FG_DIRECT split from NO_RULE');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='272';
GO
