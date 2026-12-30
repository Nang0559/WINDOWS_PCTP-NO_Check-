/* 444: cờ bắt buộc bắn linh kiện (fail-closed) + History + log bỏ qua.
   CHƯA enforce trong SP Complete (cần thân SP, xem README). Test trên QA trước. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64910,N'Sai database.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='443' AND MigrationName=N'ProductionPackSpec save') THROW 64915,N'Cần migration 443 trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='444' AND MigrationName<>N'ConsumeScanPolicy') THROW 64911,N'Số 444 đã được dùng.',1;
IF OBJECT_ID(N'MES.FVN_ConsumeScanPolicy',N'U') IS NULL
CREATE TABLE MES.FVN_ConsumeScanPolicy(
 PolicyId int IDENTITY PRIMARY KEY, SiteCode nvarchar(30) NOT NULL, PartNo nvarchar(100) NULL /* NULL = mặc định Site */,
 RequireScan bit NOT NULL DEFAULT 1, UpdatedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(), UpdatedBy nvarchar(100) NOT NULL,
 CONSTRAINT UQ_FVN_ConsumeScanPolicy UNIQUE(SiteCode,PartNo));
IF OBJECT_ID(N'MES.FVN_ConsumeScanPolicy_History',N'U') IS NULL
CREATE TABLE MES.FVN_ConsumeScanPolicy_History(
 Id bigint IDENTITY PRIMARY KEY, SiteCode nvarchar(30) NOT NULL, PartNo nvarchar(100) NULL, GiaTriCu bit NULL, GiaTriMoi bit NOT NULL,
 ThoiGian datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(), NguoiThucHien nvarchar(100) NOT NULL);
IF OBJECT_ID(N'MES.FVN_ConsumeBypassLog',N'U') IS NULL
CREATE TABLE MES.FVN_ConsumeBypassLog(
 Id bigint IDENTITY PRIMARY KEY, ProductionLotId bigint NOT NULL, OperationNo nvarchar(40) NOT NULL, InputQty decimal(19,6) NOT NULL,
 ShortageText nvarchar(max) NOT NULL, Reason nvarchar(400) NOT NULL, ApprovedBy nvarchar(100) NOT NULL,
 CreatedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());
GO
IF OBJECT_ID(N'MES.usp_FVN_ConsumeScanPolicy_GetForLot',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeScanPolicy_GetForLot;
GO
CREATE PROCEDURE MES.usp_FVN_ConsumeScanPolicy_GetForLot @ProductionLotId bigint AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Site nvarchar(30),@Part nvarchar(100);
 SELECT @Site=o.SiteCode,@Part=o.ProductPartNo FROM MES.FVN_ProductionLot l
  JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId WHERE l.ProductionLotId=@ProductionLotId;
 SELECT CAST(ISNULL((SELECT TOP(1) RequireScan FROM MES.FVN_ConsumeScanPolicy
   WHERE SiteCode=@Site AND (PartNo=@Part OR PartNo IS NULL)
   ORDER BY CASE WHEN PartNo IS NULL THEN 1 ELSE 0 END),1) AS bit) AS RequireScan;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ConsumeScanPolicy_Save',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeScanPolicy_Save;
GO
CREATE PROCEDURE MES.usp_FVN_ConsumeScanPolicy_Save @SiteCode nvarchar(30),@PartNo nvarchar(100)=NULL,@RequireScan bit,@ActorCode nvarchar(100) AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
 IF @RequireScan IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 64912,N'Thiếu giá trị hoặc người thực hiện.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 64913,N'Site không hợp lệ.',1;
 BEGIN TRANSACTION;
  DECLARE @Id int,@Old bit;
  SELECT @Id=PolicyId,@Old=RequireScan FROM MES.FVN_ConsumeScanPolicy WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND ISNULL(PartNo,N'')=ISNULL(@PartNo,N'');
  IF @Id IS NULL INSERT MES.FVN_ConsumeScanPolicy(SiteCode,PartNo,RequireScan,UpdatedBy) VALUES(@SiteCode,@PartNo,@RequireScan,@ActorCode);
  ELSE UPDATE MES.FVN_ConsumeScanPolicy SET RequireScan=@RequireScan,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode WHERE PolicyId=@Id;
  INSERT MES.FVN_ConsumeScanPolicy_History(SiteCode,PartNo,GiaTriCu,GiaTriMoi,NguoiThucHien) VALUES(@SiteCode,@PartNo,@Old,@RequireScan,@ActorCode);
 COMMIT;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ConsumeBypass_Log',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeBypass_Log;
GO
CREATE PROCEDURE MES.usp_FVN_ConsumeBypass_Log @ProductionLotId bigint,@OperationNo nvarchar(40),@InputQty decimal(19,6),
 @ShortageText nvarchar(max),@Reason nvarchar(400),@ApprovedBy nvarchar(100) AS
BEGIN
 SET NOCOUNT ON;
 IF LEN(LTRIM(RTRIM(ISNULL(@Reason,N''))))<10 OR NULLIF(LTRIM(RTRIM(@ApprovedBy)),N'') IS NULL THROW 64914,N'Cần lý do (>=10 ký tự) và người duyệt.',1;
 INSERT MES.FVN_ConsumeBypassLog(ProductionLotId,OperationNo,InputQty,ShortageText,Reason,ApprovedBy)
 VALUES(@ProductionLotId,@OperationNo,@InputQty,@ShortageText,@Reason,@ApprovedBy);
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ConsumeBypass_Log',N'P') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='444')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('444',N'ConsumeScanPolicy');
GO
