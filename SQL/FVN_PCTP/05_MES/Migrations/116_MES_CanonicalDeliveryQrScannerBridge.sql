/*
 Migration 116: canonical QR scanner bridge + delivery QR customer-part association.
 Applies after 112 and 022. It preserves legacy DOCQRCODE for the existing grid,
 while canonical FVN QR rows are written/updated in the same scanner transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 52190,'Migration 116 may run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='112')
    THROW 52191,'Migration 112 must be applied before migration 116.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='022')
    THROW 52192,'Migration 022 must be applied before migration 116.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114')
    THROW 52209,'Migration 114 must be applied before migration 116.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='115')
    THROW 52211,'Migration 115 must be applied before migration 116.',1;
GO
/* Upgrade already-installed migration 112 without editing its deployed object manually.
   TakeLot must associate the scanned QR by MAHANGHVN (customer part), not MAHANGFCC
   (factory code printed on the FCC label). */
DECLARE @definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLot',N'P'));
IF @definition IS NULL
    THROW 52193,'dbo.usp_FVN_Delivery_TakeLot is missing.',1;
IF CHARINDEX(N'AND MAHANGFCC=@ma',@definition)>0
BEGIN
    SET @definition=REPLACE(@definition,N'AND MAHANGFCC=@ma',N'AND MAHANGHVN=@ma');
    IF LEFT(LTRIM(@definition),16)=N'CREATE PROCEDURE'
        SET @definition=STUFF(@definition,CHARINDEX(N'CREATE PROCEDURE',@definition),16,N'ALTER PROCEDURE');
    ELSE IF LEFT(LTRIM(@definition),25)=N'CREATE OR ALTER PROCEDURE'
        SET @definition=STUFF(@definition,CHARINDEX(N'CREATE OR ALTER PROCEDURE',@definition),25,N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @definition;
END
ELSE IF CHARINDEX(N'AND MAHANGHVN=@ma',@definition)=0
    THROW 52194,'TakeLot QR customer-part filter is not recognized; migration stopped.',1;
GO
/* DB stream insert counterpart to migration 022 MAIN stream insert. */
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DocQrCodeDb_Insert AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DocQrCodeDb_Insert
    @SiteCode nvarchar(30),
    @LOTFCC nvarchar(1000)=NULL,
    @MAHANGFCC nvarchar(60)=NULL,
    @SLTEMFCC smallint=NULL,
    @LOTHVN nvarchar(500)=NULL,
    @MAHANGHVN nvarchar(60)=NULL,
    @SLTEMHVN smallint=NULL,
    @STATUS smallint=NULL,
    @MAFCC nvarchar(50)=NULL,
    @STT smallint=NULL,
    @KETQUA nvarchar(30)=NULL,
    @CUA nvarchar(10)=NULL,
    @TRUYEN nvarchar(50)=NULL,
    @GIO nvarchar(50)=NULL,
    @STTBAN int=NULL,
    @SUALOTHVN nchar(30)=NULL,
    @FindTem nvarchar(50)=NULL,
    @SOPHIEU nvarchar(50)=NULL,
    @PartNoFcc nvarchar(100)=NULL,
    @PartNoHvn nvarchar(100)=NULL,
    @QrRowId bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52195,'PCTP site is not registered or inactive.',1;
    IF @PartNoFcc IS NOT NULL AND NOT EXISTS
        (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNoFcc)
        THROW 52196,'FCC PartNo does not exist in IFS for this SiteCode.',1;
    IF @PartNoHvn IS NOT NULL AND NOT EXISTS
        (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNoHvn)
        THROW 52197,'HVN PartNo does not exist in IFS for this SiteCode.',1;
    IF NULLIF(LTRIM(RTRIM(@MAHANGFCC)),N'') IS NOT NULL AND @PartNoFcc IS NULL
        THROW 52198,'PartNoFcc is required when MAHANGFCC is supplied.',1;
    IF NULLIF(LTRIM(RTRIM(@MAHANGHVN)),N'') IS NOT NULL AND @PartNoHvn IS NULL
        THROW 52199,'PartNoHvn is required when MAHANGHVN is supplied.',1;
    INSERT dbo.FVN_DocQrCodeDb
      (SiteCode,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,[STATUS],MAFCC,STT,KETQUA,
       CUA,TRUYEN,GIO,STTBAN,SUALOTHVN,FindTem,SOPHIEU,PartNoFcc,PartNoHvn)
    VALUES
      (@SiteCode,@LOTFCC,@MAHANGFCC,@SLTEMFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,@STATUS,@MAFCC,@STT,@KETQUA,
       @CUA,@TRUYEN,@GIO,@STTBAN,@SUALOTHVN,@FindTem,@SOPHIEU,@PartNoFcc,@PartNoHvn);
    SET @QrRowId=SCOPE_IDENTITY();
END;
GO
/* Pair the customer QR with the canonical FCC QR row, using the exact scanned FCC identity. */
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCode_UpdatePair',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DocQrCode_UpdatePair AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DocQrCode_UpdatePair
    @SiteCode nvarchar(30),
    @QrStream varchar(10),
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
    IF @QrStream NOT IN('MAIN','DB') THROW 52200,'QrStream must be MAIN or DB.',1;
    IF NULLIF(LTRIM(RTRIM(@MAHANGHVN)),N'') IS NULL OR @PartNoHvn IS NULL
        THROW 52201,'Customer part and resolved PartNoHvn are required for QR pairing.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNoHvn)
        THROW 52202,'PartNoHvn does not exist in IFS for this SiteCode.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      ;WITH target AS
      (
        SELECT TOP(1) QrRowId,LOTHVN,MAHANGHVN,SLTEMHVN,[STATUS],KETQUA,PartNoHvn
        FROM dbo.'+QUOTENAME(@table)+N' WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@site AND STT=@stt AND MAHANGFCC=@fcc AND LOTFCC=@lot
          AND NULLIF(LOTHVN,N'''') IS NULL
        ORDER BY QrRowId DESC
      )
      UPDATE target SET LOTHVN=@lotHvn,MAHANGHVN=@maHvn,SLTEMHVN=@qty,
          [STATUS]=@status,KETQUA=@result,PartNoHvn=@partHvn;
      SET @affected=@@ROWCOUNT;';
    DECLARE @affected int=0;
    EXEC sys.sp_executesql @sql,
      N'@site nvarchar(30),@stt int,@fcc nvarchar(60),@lot nvarchar(1000),@lotHvn nvarchar(500),
        @maHvn nvarchar(60),@qty smallint,@status smallint,@result nvarchar(30),@partHvn nvarchar(100),@affected int OUTPUT',
      @SiteCode,@STT,@MAHANGFCC,@LOTFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,@STATUS,@KETQUA,@PartNoHvn,@affected OUTPUT;
    IF @affected<>1 THROW 52203,'Canonical QR row was not found or already paired.',1;
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCode_DeletePending',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DocQrCode_DeletePending AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DocQrCode_DeletePending
    @SiteCode nvarchar(30),@QrStream varchar(10),@STT int=NULL,@DeleteAll bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @QrStream NOT IN('MAIN','DB') THROW 52204,'QrStream must be MAIN or DB.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      IF EXISTS(SELECT 1 FROM dbo.'+QUOTENAME(@table)+N' WITH(UPDLOCK,HOLDLOCK)
                WHERE SiteCode=@site AND (@all=1 OR STT=@stt) AND KETQUA=N''DG'')
          THROW 52205,''Claimed QR rows cannot be deleted from the scanner session.'',1;
      DELETE dbo.'+QUOTENAME(@table)+N' WHERE SiteCode=@site AND (@all=1 OR STT=@stt);
      SET @deleted=@@ROWCOUNT;
      IF @all=0 AND @deleted<>1 THROW 52212,''Pending QR row was not found for delete.'',1;';
    DECLARE @deleted int=0;
    EXEC sys.sp_executesql @sql,N'@site nvarchar(30),@stt int,@all bit,@deleted int OUTPUT',
        @SiteCode,@STT,@DeleteAll,@deleted OUTPUT;
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCode_UpdateHvnQty',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DocQrCode_UpdateHvnQty AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DocQrCode_UpdateHvnQty
    @SiteCode nvarchar(30),@QrStream varchar(10),@STT int,@Quantity smallint
AS
BEGIN
    SET NOCOUNT ON;
    IF @QrStream NOT IN('MAIN','DB') THROW 52206,'QrStream must be MAIN or DB.',1;
    IF @Quantity<=0 THROW 52207,'Quantity must be positive.',1;
    DECLARE @table sysname=CASE @QrStream WHEN 'DB' THEN N'FVN_DocQrCodeDb' ELSE N'FVN_DocQrCode' END;
    DECLARE @sql nvarchar(max)=N'
      UPDATE dbo.'+QUOTENAME(@table)+N'
      SET SLTEMHVN=@qty
      WHERE SiteCode=@site AND STT=@stt AND KETQUA<>N''DG'';
      IF @@ROWCOUNT<>1 THROW 52208,''Pending QR row was not found or is already claimed.'',1;';
    EXEC sys.sp_executesql @sql,N'@site nvarchar(30),@stt int,@qty smallint',@SiteCode,@STT,@Quantity;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='116')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('116',N'Canonical delivery QR scanner bridge and customer-part QR association');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='116';
GO
