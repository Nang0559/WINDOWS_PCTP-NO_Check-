/*
 Migration 133: enforce delivery-session isolation for canonical QR scanner commands.
 Prerequisite: 132.
 Session identity: SiteCode + CustomerNo + DeliveryKind + QrStream.
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58000,N'Migration 133 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='132')
    THROW 58001,N'Phải chạy migration 132 trước.',1;
IF OBJECT_ID(N'dbo.FVN_DocQrCode',N'U') IS NULL
    THROW 58002,N'Thiếu bảng QR canonical MAIN.',1;
GO

ALTER PROCEDURE dbo.usp_FVN_DocQrCode_UpdatePair
    @SiteCode nvarchar(30),
    @QrStream varchar(10),
    @CustomerNo nvarchar(30),
    @DeliveryKind varchar(20),
    @STT int,
    @MAHANGFCC nvarchar(60),
    @LOTFCC nvarchar(1000),
    @LOTHVN nvarchar(500),
    @MAHANGHVN nvarchar(60),
    @SLTEMHVN smallint,
    @PartNoHvn nvarchar(100),
    @STATUS smallint=1,
    @KETQUA nvarchar(30)=N'OK'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @QrStream IS NULL OR @QrStream NOT IN('MAIN','DB') THROW 58003,'QrStream must be MAIN or DB.',1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
       OR @DeliveryKind IS NULL OR @DeliveryKind NOT IN('NORMAL','SP','DB','CUSTOMER')
       THROW 58004,'CustomerNo/DeliveryKind is required for QR pairing.',1;
    IF NULLIF(LTRIM(RTRIM(@MAHANGHVN)),N'') IS NULL OR @PartNoHvn IS NULL
       THROW 58005,'Customer part and resolved PartNoHvn are required.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNoHvn)
       THROW 58006,'PartNoHvn does not exist in IFS for this SiteCode.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      ;WITH target AS
      (
        SELECT TOP(1) QrRowId,LOTHVN,MAHANGHVN,SLTEMHVN,[STATUS],KETQUA,PartNoHvn
        FROM dbo.'+QUOTENAME(@table)+N' WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
          AND STT=@stt AND MAHANGFCC=@fcc AND LOTFCC=@lot
          AND NULLIF(LOTHVN,N'''') IS NULL
        ORDER BY QrRowId DESC
      )
      UPDATE target SET LOTHVN=@lotHvn,MAHANGHVN=@maHvn,SLTEMHVN=@qty,
          [STATUS]=@status,KETQUA=@result,PartNoHvn=@partHvn;
      SET @affected=@@ROWCOUNT;';
    DECLARE @affected int=0;
    EXEC sys.sp_executesql @sql,
      N'@site nvarchar(30),@customer nvarchar(30),@kind varchar(20),@stt int,
        @fcc nvarchar(60),@lot nvarchar(1000),@lotHvn nvarchar(500),@maHvn nvarchar(60),
        @qty smallint,@status smallint,@result nvarchar(30),@partHvn nvarchar(100),@affected int OUTPUT',
      @SiteCode,@CustomerNo,@DeliveryKind,@STT,@MAHANGFCC,@LOTFCC,@LOTHVN,@MAHANGHVN,
      @SLTEMHVN,@STATUS,@KETQUA,@PartNoHvn,@affected OUTPUT;
    IF @affected<>1 THROW 58007,'Canonical QR row was not found in this delivery session or already paired.',1;
END;
GO

ALTER PROCEDURE dbo.usp_FVN_DocQrCode_DeletePending
    @SiteCode nvarchar(30),
    @QrStream varchar(10),
    @CustomerNo nvarchar(30),
    @DeliveryKind varchar(20),
    @STT int=NULL,
    @DeleteAll bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @QrStream IS NULL OR @QrStream NOT IN('MAIN','DB') THROW 58008,'QrStream must be MAIN or DB.',1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
       OR @DeliveryKind IS NULL OR @DeliveryKind NOT IN('NORMAL','SP','DB','CUSTOMER')
       THROW 58009,'CustomerNo/DeliveryKind is required for QR deletion.',1;
    IF @DeleteAll=0 AND (@STT IS NULL OR @STT<=0)
       THROW 58010,'STT is required when deleting one QR row.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      IF EXISTS(SELECT 1 FROM dbo.'+QUOTENAME(@table)+N' WITH(UPDLOCK,HOLDLOCK)
                WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
                  AND (@all=1 OR STT=@stt) AND KETQUA=N''DG'')
          THROW 58011,''Claimed QR rows cannot be deleted from the delivery session.'',1;
      DELETE dbo.'+QUOTENAME(@table)+N'
      WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
        AND (@all=1 OR STT=@stt);
      SET @deleted=@@ROWCOUNT;
      IF @all=0 AND @deleted<>1
          THROW 58012,''Pending QR row was not found in this delivery session.'',1;';
    DECLARE @deleted int=0;
    EXEC sys.sp_executesql @sql,
      N'@site nvarchar(30),@customer nvarchar(30),@kind varchar(20),@stt int,@all bit,@deleted int OUTPUT',
      @SiteCode,@CustomerNo,@DeliveryKind,@STT,@DeleteAll,@deleted OUTPUT;
END;
GO

ALTER PROCEDURE dbo.usp_FVN_DocQrCode_UpdateHvnQty
    @SiteCode nvarchar(30),
    @QrStream varchar(10),
    @CustomerNo nvarchar(30),
    @DeliveryKind varchar(20),
    @STT int,
    @Quantity smallint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @QrStream IS NULL OR @QrStream NOT IN('MAIN','DB') THROW 58013,'QrStream must be MAIN or DB.',1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
       OR @DeliveryKind IS NULL OR @DeliveryKind NOT IN('NORMAL','SP','DB','CUSTOMER')
       THROW 58014,'CustomerNo/DeliveryKind is required for QR quantity update.',1;
    IF @Quantity<=0 THROW 58015,'Quantity must be positive.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      UPDATE dbo.'+QUOTENAME(@table)+N'
      SET SLTEMHVN=@qty
      WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
        AND STT=@stt AND ISNULL(KETQUA,N'''')<>N''DG'';
      IF @@ROWCOUNT<>1
          THROW 58016,''Pending QR row was not found in this delivery session or is already claimed.'',1;';
    EXEC sys.sp_executesql @sql,
      N'@site nvarchar(30),@customer nvarchar(30),@kind varchar(20),@stt int,@qty smallint',
      @SiteCode,@CustomerNo,@DeliveryKind,@STT,@Quantity;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='133')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('133',N'Delivery QR pair, quantity and delete commands scoped to delivery session');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='133';
GO
