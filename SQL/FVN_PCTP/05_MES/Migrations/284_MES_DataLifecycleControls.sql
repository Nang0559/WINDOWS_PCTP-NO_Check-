/*
 Migration 284: điều khiển vòng đời dữ liệu 20 năm (Phase 2/5 của DATA_LIFECYCLE_20_YEAR_DESIGN.md). KHÔNG di chuyển / xóa dữ liệu.
  1. MES.FVN_DataRetentionPolicy : mỗi lớp dữ liệu có ngưỡng HOT/WARM (ngày), số năm giữ tối thiểu, chế độ archive và cờ PurgeAllowed (mặc định 0).
     Zone HOT/WARM/COLD hiện là PHÂN LOẠI LOGIC theo tuổi bản ghi (dùng cho tra cứu và báo cáo); chưa có bản ghi nào bị chuyển chỗ.
  2. MES.FVN_DataHold            : giữ dữ liệu theo LOT / mã hàng / khách / đơn / Site (pháp lý, chất lượng, khiếu nại). Hold ACTIVE chặn mọi archive/purge sau này.
  3. MES.FVN_DataLifecycleAudit  : nhật ký chỉ-thêm cho mọi thay đổi chính sách / hold.
  4. Procedure: usp_FVN_DataHold_Place, usp_FVN_DataHold_Release, usp_FVN_DataRetentionPolicy_SetZones. Không có procedure bật PurgeAllowed:
     xóa dữ liệu nghiệp vụ cần quyết định riêng (phần 6 và 9 của design doc).
  5. RBAC: SYSTEM.DATA_HISTORY (tra cứu), SYSTEM.DATA_LIFECYCLE (chính sách / hold / tăng trưởng).
 Cần 281. THROW 63710-63729. SQL Server 2016 RTM compatible. Re-runnable. Chưa chạy thử trên SQL Server. Rollback: Rollback/284_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63710,N'Migration 284 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='281')
    THROW 63711,N'Cần áp dụng migration 281 trước migration 284.',1;
IF OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NULL
    THROW 63712,N'Thiếu bảng RBAC (SEC.FunctionCatalog / SEC.RoleFunctionPermission).',1;
GO
IF OBJECT_ID(N'MES.FVN_DataRetentionPolicy',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DataRetentionPolicy
    (
        PolicyId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DataRetentionPolicy PRIMARY KEY,
        DataClass varchar(40) NOT NULL,
        SchemaName sysname NOT NULL,
        TableName sysname NOT NULL,
        HotDays int NOT NULL,
        WarmDays int NOT NULL,
        MinRetentionYears int NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Years DEFAULT(20),
        ArchiveMode varchar(20) NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Mode DEFAULT('NONE'),
        PurgeAllowed bit NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Purge DEFAULT(0),
        IsEnabled bit NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Enabled DEFAULT(1),
        PolicyVersion int NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_Ver DEFAULT(1),
        Note nvarchar(400) NULL,
        UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_At DEFAULT(SYSUTCDATETIME()),
        UpdatedBy nvarchar(100) NOT NULL CONSTRAINT DF_FVN_DataRetentionPolicy_By DEFAULT(N'migration'),
        CONSTRAINT UQ_FVN_DataRetentionPolicy_Class UNIQUE(DataClass),
        CONSTRAINT CK_FVN_DataRetentionPolicy_Zone CHECK(HotDays>=7 AND WarmDays>HotDays),
        CONSTRAINT CK_FVN_DataRetentionPolicy_Years CHECK(MinRetentionYears>=1),
        CONSTRAINT CK_FVN_DataRetentionPolicy_Mode CHECK(ArchiveMode IN('NONE','ARCHIVE_TABLE','FILEGROUP','PARTITION'))
    );
END;
GO
IF OBJECT_ID(N'MES.FVN_DataHold',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DataHold
    (
        HoldId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DataHold PRIMARY KEY,
        SiteCode nvarchar(30) NULL,
        ScopeType varchar(12) NOT NULL,
        ScopeValue nvarchar(120) NOT NULL,
        FromUtc datetime2(3) NULL,
        ToUtc datetime2(3) NULL,
        Reason nvarchar(400) NOT NULL,
        HoldStatus varchar(10) NOT NULL CONSTRAINT DF_FVN_DataHold_Status DEFAULT('ACTIVE'),
        ReviewDate date NULL,
        PlacedBy nvarchar(100) NOT NULL,
        PlacedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DataHold_At DEFAULT(SYSUTCDATETIME()),
        ReleasedBy nvarchar(100) NULL,
        ReleasedAtUtc datetime2(3) NULL,
        ReleaseReason nvarchar(400) NULL,
        CONSTRAINT CK_FVN_DataHold_Scope CHECK(ScopeType IN('LOT','PART','CUSTOMER','ORDER','SITE')),
        CONSTRAINT CK_FVN_DataHold_Status CHECK(HoldStatus IN('ACTIVE','RELEASED')),
        CONSTRAINT CK_FVN_DataHold_Range CHECK(ToUtc IS NULL OR FromUtc IS NULL OR ToUtc>FromUtc)
    );
    CREATE INDEX IX_FVN_DataHold_Active ON MES.FVN_DataHold(HoldStatus,ScopeType,ScopeValue) INCLUDE(SiteCode,FromUtc,ToUtc);
END;
GO
IF OBJECT_ID(N'MES.FVN_DataLifecycleAudit',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DataLifecycleAudit
    (
        AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DataLifecycleAudit PRIMARY KEY,
        EventType varchar(30) NOT NULL,
        ObjectName nvarchar(200) NOT NULL,
        Detail nvarchar(1000) NULL,
        ActorCode nvarchar(100) NOT NULL,
        AtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DataLifecycleAudit_At DEFAULT(SYSUTCDATETIME())
    );
END;
GO
/* Seed: chỉ lớp dữ liệu có nguồn thời gian đã xác nhận ở audit. ArchiveMode=NONE, PurgeAllowed=0: chưa archive/xóa gì. */
INSERT MES.FVN_DataRetentionPolicy(DataClass,SchemaName,TableName,HotDays,WarmDays,MinRetentionYears,Note)
SELECT v.DataClass,v.SchemaName,v.TableName,v.HotDays,v.WarmDays,20,v.Note
FROM (VALUES
 ('INVENTORY_LEDGER',  N'MES',N'FVN_InventoryTransaction',   90,  730,N'Sổ cái tồn bất biến (TransactionAtUtc). Không archive/purge khi chưa có thiết kế phụ thuộc FK.'),
 ('DELIVERY_SCAN',     N'MES',N'FVN_DeliveryScan',            90,  730,N'Bằng chứng quét giao hàng (ScannedAtUtc).'),
 ('MATERIAL_EXEC_EVENT',N'MES',N'FVN_MaterialExecutionEvent', 90,  730,N'Sự kiện vật tư sản xuất (EventAtUtc).'),
 ('MATERIAL_LOT',      N'MES',N'FVN_MaterialLot',            365, 1825,N'Danh tính LOT: luôn truy xuất được; không archive khi còn bằng chứng phụ thuộc.')
) v(DataClass,SchemaName,TableName,HotDays,WarmDays,Note)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_DataRetentionPolicy p WHERE p.DataClass=v.DataClass);
GO
IF OBJECT_ID(N'MES.usp_FVN_DataHold_Place',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_DataHold_Place AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DataHold_Place
    @SiteCode nvarchar(30)=NULL,@ScopeType varchar(12),@ScopeValue nvarchar(120),
    @FromUtc datetime2(3)=NULL,@ToUtc datetime2(3)=NULL,@Reason nvarchar(400),@ReviewDate date=NULL,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=NULLIF(UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),N'');
    SET @ScopeType=UPPER(LTRIM(RTRIM(ISNULL(@ScopeType,''))));
    SET @ScopeValue=NULLIF(LTRIM(RTRIM(ISNULL(@ScopeValue,N''))),N'');
    SET @Reason=NULLIF(LTRIM(RTRIM(ISNULL(@Reason,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @ScopeType NOT IN('LOT','PART','CUSTOMER','ORDER','SITE') THROW 63713,N'ScopeType phải là LOT, PART, CUSTOMER, ORDER hoặc SITE.',1;
    IF @ScopeValue IS NULL OR @Reason IS NULL OR @ActorCode IS NULL THROW 63714,N'Phạm vi, lý do và người thực hiện là bắt buộc.',1;
    IF @FromUtc IS NOT NULL AND @ToUtc IS NOT NULL AND @ToUtc<=@FromUtc THROW 63715,N'ToUtc phải lớn hơn FromUtc.',1;
    BEGIN TRANSACTION;
    DECLARE @Id bigint;
    INSERT MES.FVN_DataHold(SiteCode,ScopeType,ScopeValue,FromUtc,ToUtc,Reason,ReviewDate,PlacedBy)
    VALUES(@SiteCode,@ScopeType,@ScopeValue,@FromUtc,@ToUtc,@Reason,@ReviewDate,@ActorCode);
    SET @Id=SCOPE_IDENTITY();
    INSERT MES.FVN_DataLifecycleAudit(EventType,ObjectName,Detail,ActorCode)
    VALUES('HOLD_PLACED',CONCAT(N'MES.FVN_DataHold#',@Id),CONCAT(@ScopeType,N'=',@ScopeValue,N'; ',@Reason),@ActorCode);
    COMMIT TRANSACTION;
    SELECT HoldId,SiteCode,ScopeType,ScopeValue,HoldStatus FROM MES.FVN_DataHold WHERE HoldId=@Id;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_DataHold_Release',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_DataHold_Release AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DataHold_Release @HoldId bigint,@ReleaseReason nvarchar(400),@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ReleaseReason=NULLIF(LTRIM(RTRIM(ISNULL(@ReleaseReason,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @ReleaseReason IS NULL OR @ActorCode IS NULL THROW 63716,N'Lý do gỡ hold và người thực hiện là bắt buộc.',1;
    BEGIN TRANSACTION;
    UPDATE MES.FVN_DataHold WITH(UPDLOCK,HOLDLOCK)
       SET HoldStatus='RELEASED',ReleasedBy=@ActorCode,ReleasedAtUtc=SYSUTCDATETIME(),ReleaseReason=@ReleaseReason
     WHERE HoldId=@HoldId AND HoldStatus='ACTIVE';
    IF @@ROWCOUNT=0 THROW 63717,N'Hold không tồn tại hoặc đã được gỡ.',1;
    INSERT MES.FVN_DataLifecycleAudit(EventType,ObjectName,Detail,ActorCode)
    VALUES('HOLD_RELEASED',CONCAT(N'MES.FVN_DataHold#',@HoldId),@ReleaseReason,@ActorCode);
    COMMIT TRANSACTION;
    SELECT HoldId,HoldStatus FROM MES.FVN_DataHold WHERE HoldId=@HoldId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_DataRetentionPolicy_SetZones',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_DataRetentionPolicy_SetZones AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DataRetentionPolicy_SetZones
    @DataClass varchar(40),@HotDays int,@WarmDays int,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @ActorCode IS NULL THROW 63718,N'Người thực hiện là bắt buộc.',1;
    IF @HotDays<7 OR @WarmDays<=@HotDays THROW 63719,N'Cần HotDays >= 7 và WarmDays > HotDays.',1;
    BEGIN TRANSACTION;
    DECLARE @OldHot int,@OldWarm int;
    SELECT @OldHot=HotDays,@OldWarm=WarmDays FROM MES.FVN_DataRetentionPolicy WITH(UPDLOCK,HOLDLOCK) WHERE DataClass=@DataClass;
    IF @OldHot IS NULL THROW 63720,N'Không có lớp dữ liệu này.',1;
    UPDATE MES.FVN_DataRetentionPolicy
       SET HotDays=@HotDays,WarmDays=@WarmDays,PolicyVersion=PolicyVersion+1,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
     WHERE DataClass=@DataClass;
    INSERT MES.FVN_DataLifecycleAudit(EventType,ObjectName,Detail,ActorCode)
    VALUES('POLICY_ZONES',CONCAT(N'MES.FVN_DataRetentionPolicy:',@DataClass),
           CONCAT(N'Hot ',@OldHot,N'→',@HotDays,N'; Warm ',@OldWarm,N'→',@WarmDays),@ActorCode);
    COMMIT TRANSACTION;
    SELECT DataClass,HotDays,WarmDays,PolicyVersion FROM MES.FVN_DataRetentionPolicy WHERE DataClass=@DataClass;
END;
GO
/* RBAC theo mẫu SYSTEM.FIFO_CONFIG (module SYSTEM). SYSTEM_ADMIN có mọi quyền; người đang xem tồn kho thành phẩm được tra cứu lịch sử. */
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @f TABLE(FunctionCode varchar(100) PRIMARY KEY,FunctionName nvarchar(200),SortOrder int);
    INSERT @f VALUES
     ('SYSTEM.DATA_HISTORY',   N'Tra cứu lịch sử thống nhất (HOT / WARM / COLD)',         940),
     ('SYSTEM.DATA_LIFECYCLE', N'Vòng đời dữ liệu: tăng trưởng, chính sách, data hold',    950);
    INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,SortOrder)
    SELECT f.FunctionCode,'SYSTEM',f.FunctionName,f.SortOrder FROM @f f
    WHERE NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);
    INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
    SELECT r.RoleId,f.FunctionCode,a.ActionCode,1
    FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @f f
    WHERE r.RoleCode='SYSTEM_ADMIN'
      AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission p WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);
    INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
    SELECT p.RoleId,'SYSTEM.DATA_HISTORY','VIEW',1
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode='WAREHOUSE.STOCK_VIEW' AND p.ActionCode='VIEW' AND p.IsAllowed=1
      AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode='SYSTEM.DATA_HISTORY' AND x.ActionCode='VIEW');
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='284')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('284',N'Data lifecycle controls: retention policy, data hold, audit, RBAC (no data moved)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='284';
GO
