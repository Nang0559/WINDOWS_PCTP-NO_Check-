/* 349 - Định danh tem thống nhất cho linh kiện / bán thành phẩm / thành phẩm.
   Một khuôn QR: <tiền tố loại>|<mã lô>|<số thứ tự>  (FVN| linh kiện, FVNWIP| bán thành phẩm, FVNFG| thành phẩm).
   1. MES.FVN_MergedLot + MES.FVN_MergedLotSeq: mã lô ghép GH-<Site>-<nnnn> (cấp trong giao dịch, có khóa, không dùng lại).
   2. MES.FVN_HandlingUnit.MergedLotCode: HU ghép mang mã lô ghép; DB vẫn lưu từng LOT thật trong FVN_HandlingUnitContent.
   3. Chặn trùng: mã GH- không được trùng/giống LotNo thật (trigger trên FVN_MaterialLot và FVN_MergedLot).
   4. MES.usp_FVN_Tem_NextTemNo: số thứ tự kế tiếp theo mã lô cho MỌI loại tem (đọc mọi tiền tố trong dbo.FVN_QrPrefix);
      usp_FVN_ComponentLot_NextTemNo (234) chuyển thành lớp vỏ gọi hàm này => hết logic đếm thứ tự thứ hai.
   5. MES.ufn_FVN_BuildTemQr: dựng QR từ loại + mã lô + STT theo tiền tố đang phát (FVN_QrPrefix.IsEmitted).
   Không đổi tồn kho, không đổi tiền tố đang in (IsEmitted giữ nguyên) và không sửa HU cũ. SQL Server 2016, chạy lại được.
   Yêu cầu 234 và 348. Rollback: Rollback/349_ROLLBACK.sql */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64900,N'Migration 349 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='234')
    THROW 64901,N'Cần áp dụng migration 234 trước 349.',1;
IF OBJECT_ID(N'dbo.FVN_QrPrefix',N'U') IS NULL OR OBJECT_ID(N'dbo.ufn_FVN_QrKind',N'FN') IS NULL
    THROW 64902,N'Cần áp dụng migration 348 (dbo.FVN_QrPrefix, dbo.ufn_FVN_QrKind) trước 349.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
    THROW 64903,N'Thiếu MES.FVN_HandlingUnit / MES.FVN_MaterialLot.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='348')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('348',N'QR kind registry (dbo.FVN_QrPrefix, ufn_FVN_QrKind)');
GO

/* ---------- 1. Mã lô ghép ---------- */
IF OBJECT_ID(N'MES.FVN_MergedLotSeq',N'U') IS NULL
    CREATE TABLE MES.FVN_MergedLotSeq
    (
        SiteCode nvarchar(30) NOT NULL CONSTRAINT PK_FVN_MergedLotSeq PRIMARY KEY,
        LastSeq  int NOT NULL CONSTRAINT DF_FVN_MergedLotSeq_Last DEFAULT(0)
    );
GO
IF OBJECT_ID(N'MES.FVN_MergedLot',N'U') IS NULL
    CREATE TABLE MES.FVN_MergedLot
    (
        MergedLotCode nvarchar(120) NOT NULL CONSTRAINT PK_FVN_MergedLot PRIMARY KEY,
        SiteCode      nvarchar(30)  NOT NULL,
        SeqNo         int           NOT NULL,
        CreatedBy     nvarchar(128) NOT NULL,
        CreatedAtUtc  datetime2(3)  NOT NULL CONSTRAINT DF_FVN_MergedLot_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT UQ_FVN_MergedLot_SiteSeq UNIQUE(SiteCode,SeqNo),
        CONSTRAINT CK_FVN_MergedLot_Prefix CHECK(LEFT(MergedLotCode,3)=N'GH-' AND CHARINDEX(N'|',MergedLotCode)=0)
    );
GO
IF OBJECT_ID(N'MES.tr_FVN_MergedLot_NoRealLotClash',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_MergedLot_NoRealLotClash ON MES.FVN_MergedLot AFTER INSERT, UPDATE AS RETURN;');
GO
ALTER TRIGGER MES.tr_FVN_MergedLot_NoRealLotClash ON MES.FVN_MergedLot AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i JOIN MES.FVN_MaterialLot m ON m.LotNo=i.MergedLotCode)
        THROW 64910,N'Mã lô ghép trùng với LotNo thật trong FVN_MaterialLot.',1;
END;
GO
IF OBJECT_ID(N'MES.tr_FVN_MaterialLot_NoMergedPrefix',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_MaterialLot_NoMergedPrefix ON MES.FVN_MaterialLot AFTER INSERT, UPDATE AS RETURN;');
GO
ALTER TRIGGER MES.tr_FVN_MaterialLot_NoMergedPrefix ON MES.FVN_MaterialLot AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i WHERE LEFT(i.LotNo,3)=N'GH-' OR EXISTS(SELECT 1 FROM MES.FVN_MergedLot g WHERE g.MergedLotCode=i.LotNo))
        THROW 64911,N'LotNo thật không được bắt đầu bằng GH- (tiền tố dành cho mã lô ghép) hoặc trùng mã lô ghép.',1;
END;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'MergedLotCode') IS NULL
    ALTER TABLE MES.FVN_HandlingUnit ADD MergedLotCode nvarchar(120) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HandlingUnit_MergedLot')
    ALTER TABLE MES.FVN_HandlingUnit WITH CHECK ADD CONSTRAINT FK_FVN_HandlingUnit_MergedLot
        FOREIGN KEY(MergedLotCode) REFERENCES MES.FVN_MergedLot(MergedLotCode);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HandlingUnit_MergedLot' AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnit'))
    CREATE INDEX IX_FVN_HandlingUnit_MergedLot ON MES.FVN_HandlingUnit(MergedLotCode) WHERE MergedLotCode IS NOT NULL;
GO

/* Cấp mã lô ghép kế tiếp của Site. Gọi trong giao dịch của chứng từ MERGE; rollback giao dịch thì số cũng quay lại. */
IF OBJECT_ID(N'MES.usp_FVN_MergedLot_Issue',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_MergedLot_Issue AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_MergedLot_Issue
    @SiteCode nvarchar(30), @CreatedBy nvarchar(128), @MergedLotCode nvarchar(120) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF XACT_STATE()=0 THROW 64912,N'usp_FVN_MergedLot_Issue phải chạy trong giao dịch của chứng từ ghép.',1;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL THROW 64913,N'Thiếu SiteCode.',1;
    DECLARE @Seq int;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_MergedLotSeq WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode)
        INSERT MES.FVN_MergedLotSeq(SiteCode,LastSeq) VALUES(@SiteCode,0);
    UPDATE MES.FVN_MergedLotSeq SET @Seq=LastSeq=LastSeq+1 WHERE SiteCode=@SiteCode;
    IF @Seq>9999 THROW 64914,N'Hết dải mã lô ghép 4 chữ số của Site; cần mở rộng định dạng.',1;
    SET @MergedLotCode=N'GH-'+@SiteCode+N'-'+RIGHT(N'0000'+CONVERT(nvarchar(10),@Seq),4);
    INSERT MES.FVN_MergedLot(MergedLotCode,SiteCode,SeqNo,CreatedBy) VALUES(@MergedLotCode,@SiteCode,@Seq,@CreatedBy);
END;
GO

/* ---------- 2. Số thứ tự tem dùng chung ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Tem_NextTemNo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Tem_NextTemNo
    @SiteCode nvarchar(30), @LotCode nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    /* Cùng khóa với 234 để mọi đường cấp số loại trừ nhau. */
    EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode,@LotNo=@LotCode;
    DECLARE @MaxLot int=0,@MaxHu int=0;
    IF OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NOT NULL
        SELECT @MaxLot=ISNULL(MAX(TemNo),0) FROM MES.FVN_ComponentLot WHERE LotNo=@LotCode;
    /* Mọi tiền tố đọc được (mới + alias cũ) của loại tem theo mã lô: FVN|,FVN1|,FVNFG|,FVNWIP|... (không tính FVN2|). */
    SELECT @MaxHu=ISNULL(MAX(TRY_CONVERT(int,SUBSTRING(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+2,20))),0)
    FROM dbo.FVN_QrPrefix p
    JOIN MES.FVN_HandlingUnit h
      ON LEFT(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+1)=p.Prefix+@LotCode+N'|'
    WHERE p.Kind<>'PALLET_PROCESS' AND p.Prefix LIKE N'%|';
    SET @TemNo=CASE WHEN @MaxLot>@MaxHu THEN @MaxLot ELSE @MaxHu END+1;
END;
GO
/* 234 giữ chữ ký cũ nhưng không còn logic riêng. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_NextTemNo',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo
    @SiteCode nvarchar(30), @LotNo nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@TemNo OUTPUT;
END;
GO

/* ---------- 3. Dựng QR ---------- */
IF OBJECT_ID(N'MES.ufn_FVN_BuildTemQr',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_BuildTemQr(@Kind varchar(20), @LotCode nvarchar(120), @TemNo int) RETURNS nvarchar(120) AS BEGIN RETURN NULL; END;');
GO
ALTER FUNCTION MES.ufn_FVN_BuildTemQr(@Kind varchar(20), @LotCode nvarchar(120), @TemNo int)
RETURNS nvarchar(120)
AS
BEGIN
    DECLARE @Prefix nvarchar(16);
    SELECT TOP(1) @Prefix=Prefix FROM dbo.FVN_QrPrefix
    WHERE Kind=@Kind AND IsEmitted=1 AND Prefix LIKE N'%|' ORDER BY IsLegacy ASC, LEN(Prefix) DESC;
    IF @Prefix IS NULL OR NULLIF(@LotCode,N'') IS NULL OR @TemNo IS NULL OR @TemNo<=0 OR CHARINDEX(N'|',@LotCode)>0 RETURN NULL;
    RETURN @Prefix+@LotCode+N'|'+CONVERT(nvarchar(9),@TemNo);
END;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_MergedLot_Issue TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_Tem_NextTemNo TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_NextTemNo TO MES_Operator;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='349')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('349',N'Unified tem identity: merged lot code, shared tem numbering, QR builder');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('348','349');
GO
