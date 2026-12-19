/* 374 - SQL cấp LabelId theo UNIFIED_LABEL_STANDARD.md §3 (định danh tem toàn cục, bất biến, không tái sử dụng).
   1. MES.FVN_LabelIdentity: sổ định danh chỉ thêm. LabelId = UUID chữ thường 36 ký tự (một trong hai dạng codec chấp nhận,
      FvnLabelCodec.IsValidLabelId); so sánh phân biệt hoa/thường (BIN2). Unique theo LabelId và theo IdempotencyKey.
      Trigger chặn UPDATE/DELETE: LabelId không bao giờ được sửa, xóa hay dùng lại, kể cả khi HU VOID/RETIRED/SHIPPED/CONSUMED.
   2. MES.usp_FVN_Label_Allocate: cấp LabelId có idempotency. Cùng khóa + cùng Site/Category/Type trả lại LabelId đã cấp;
      cùng khóa nhưng khác tham số => lỗi (không cấp ID thứ hai).
   3. MES.FVN_HandlingUnit.LabelId (NULL) + unique có lọc; MES.usp_FVN_HandlingUnit_AssignLabelId gắn đúng một lần.
   KHÔNG đổi QrPayload, HandlingUnitUid, tồn kho, HU cũ; KHÔNG backfill HU cũ (QR cũ không thuộc contract mới, §14 bước 7).
   Chưa sửa các thủ tục tạo HU/AllocateQr (350/370): việc nối LabelId vào các writer và dựng QR v3 là bước sau.
   QUYẾT ĐỊNH CẦN CHỐT: dùng UUID (không phải ULID) để SQL tự cấp được; đổi sang ULID chỉ phải đổi CHECK + hàm cấp ở đây.
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 373. Rollback: Rollback/374_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66100,N'Migration 374 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='373')
    THROW 66101,N'Cần migration 373 trước 374.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_PCTPSite',N'U') IS NULL
    THROW 66102,N'Thiếu MES.FVN_HandlingUnit hoặc dbo.FVN_PCTPSite.',1;
GO

/* ---------- 1. Sổ định danh LabelId ---------- */
IF OBJECT_ID(N'MES.FVN_LabelIdentity',N'U') IS NULL
    CREATE TABLE MES.FVN_LabelIdentity
    (
        LabelIdentityId bigint IDENTITY(1,1) NOT NULL,
        LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        LabelCategory varchar(10) NOT NULL,
        LabelType varchar(8) NOT NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        IssuedBy nvarchar(128) NOT NULL,
        IssuedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LabelIdentity_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_LabelIdentity PRIMARY KEY(LabelIdentityId),
        CONSTRAINT UQ_FVN_LabelIdentity_LabelId UNIQUE(LabelId),
        CONSTRAINT UQ_FVN_LabelIdentity_Key UNIQUE(IdempotencyKey),
        CONSTRAINT FK_FVN_LabelIdentity_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_LabelIdentity_Category CHECK(LabelCategory IN('COMPONENT','WIP','FG')),
        CONSTRAINT CK_FVN_LabelIdentity_Type CHECK(LabelType IN('CARTON','PALLET')),
        CONSTRAINT CK_FVN_LabelIdentity_Format CHECK(LabelId LIKE '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]' COLLATE Latin1_General_100_BIN2)
    );
GO
IF OBJECT_ID(N'MES.tr_FVN_LabelIdentity_Immutable',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_LabelIdentity_Immutable ON MES.FVN_LabelIdentity AFTER UPDATE, DELETE AS RETURN;');
GO
ALTER TRIGGER MES.tr_FVN_LabelIdentity_Immutable ON MES.FVN_LabelIdentity AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 66110,N'FVN_LabelIdentity chỉ thêm: LabelId không được sửa, xóa hoặc tái sử dụng (UNIFIED_LABEL_STANDARD §3).',1;
END;
GO

/* ---------- 2. Bộ cấp LabelId (idempotent) ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Label_Allocate',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Label_Allocate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Label_Allocate
    @SiteCode nvarchar(30), @LabelCategory varchar(10), @LabelType varchar(8),
    @IdempotencyKey nvarchar(180), @ActorCode nvarchar(128),
    @LabelId varchar(36) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @LabelId=NULL;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 66111,N'Site, IdempotencyKey và ActorCode là bắt buộc để cấp LabelId.',1;
    IF @LabelCategory NOT IN('COMPONENT','WIP','FG') OR @LabelType NOT IN('CARTON','PALLET')
        THROW 66112,N'LabelCategory phải là COMPONENT/WIP/FG và LabelType phải là CARTON/PALLET.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode)
        THROW 66113,N'Site không tồn tại.',1;

    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END, @lock int,
            @Res nvarchar(200)=N'FVN_LabelAllocate:'+LTRIM(RTRIM(@IdempotencyKey));
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;
        EXEC @lock=sys.sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @lock<0 THROW 66114,N'Không lấy được khóa cấp LabelId; thử lại.',1;

        DECLARE @ExSite nvarchar(30),@ExCat varchar(10),@ExType varchar(8);
        SELECT @LabelId=LabelId,@ExSite=SiteCode,@ExCat=LabelCategory,@ExType=LabelType
        FROM MES.FVN_LabelIdentity WHERE IdempotencyKey=LTRIM(RTRIM(@IdempotencyKey));
        IF @LabelId IS NOT NULL
        BEGIN
            IF @ExSite<>@SiteCode OR @ExCat<>@LabelCategory OR @ExType<>@LabelType
                THROW 66115,N'IdempotencyKey đã dùng cho tem khác Site/Category/Type; không cấp LabelId thứ hai.',1;
        END
        ELSE
        BEGIN
            SET @LabelId=LOWER(CONVERT(varchar(36),NEWID()));
            INSERT MES.FVN_LabelIdentity(LabelId,SiteCode,LabelCategory,LabelType,IdempotencyKey,IssuedBy)
            VALUES(@LabelId,@SiteCode,@LabelCategory,@LabelType,LTRIM(RTRIM(@IdempotencyKey)),LTRIM(RTRIM(@ActorCode)));
        END;
        IF @own=1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        SET @LabelId=NULL;
        THROW;
    END CATCH;
END;
GO

/* ---------- 3. Cột LabelId trên HU + gắn đúng một lần ---------- */
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'LabelId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnit ADD LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HandlingUnit_LabelIdentity')
    ALTER TABLE MES.FVN_HandlingUnit WITH CHECK ADD CONSTRAINT FK_FVN_HandlingUnit_LabelIdentity
        FOREIGN KEY(LabelId) REFERENCES MES.FVN_LabelIdentity(LabelId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_HandlingUnit_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnit'))
    CREATE UNIQUE INDEX UX_FVN_HandlingUnit_LabelId ON MES.FVN_HandlingUnit(LabelId) WHERE LabelId IS NOT NULL;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AssignLabelId',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_AssignLabelId AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_AssignLabelId
    @HandlingUnitId bigint, @LabelId varchar(36)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 66116,N'AssignLabelId phải chạy trong giao dịch của chứng từ tạo HU.',1;
    DECLARE @HuSite nvarchar(30),@Cur varchar(36),@LblSite nvarchar(30);
    SELECT @HuSite=SiteCode,@Cur=LabelId FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HandlingUnitId;
    IF @HuSite IS NULL THROW 66117,N'Không tìm thấy HU.',1;
    SELECT @LblSite=SiteCode FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId;
    IF @LblSite IS NULL THROW 66118,N'LabelId chưa được cấp qua usp_FVN_Label_Allocate.',1;
    IF @LblSite<>@HuSite THROW 66119,N'LabelId thuộc Site khác với HU.',1;
    IF @Cur IS NOT NULL
    BEGIN
        IF @Cur=@LabelId RETURN;                                  -- chạy lại cùng giá trị: idempotent
        THROW 66120,N'HU đã có LabelId khác; LabelId bất biến, HU mới phải nhận LabelId mới.',1;
    END;
    UPDATE MES.FVN_HandlingUnit SET LabelId=@LabelId WHERE HandlingUnitId=@HandlingUnitId AND LabelId IS NULL;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='374')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('374',N'FVN LabelId identity ledger, allocator, HU.LabelId');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='374';
GO
