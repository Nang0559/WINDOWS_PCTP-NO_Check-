/* 441: OrderNo rong -> SQL tu sinh yyMMdd(ngay ke hoach)-LotLine-NNN; them UNIQUE(SiteCode,OrderNo).
   Va tren dinh nghia dang chay, co backup. CHUA CHAY: test FVN_PCTP_QA truoc. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64800,'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 64801,'Session dang co transaction mo.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='441' AND MigrationName<>N'ProductionOrder auto OrderNo')
 THROW 64802,'So 441 da duoc dung.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder GROUP BY SiteCode,OrderNo HAVING COUNT(*)>1)
 THROW 64803,'Dang co OrderNo trung: xu ly truoc.',1;

BEGIN TRY
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM sys.indexes i WHERE i.object_id=OBJECT_ID(N'MES.FVN_ProductionOrder')
   AND i.is_unique=1 AND i.has_filter=0
   AND (SELECT COUNT(*) FROM sys.index_columns k WHERE k.object_id=i.object_id AND k.index_id=i.index_id AND k.key_ordinal>0)=2
   AND (SELECT COUNT(*) FROM sys.index_columns k JOIN sys.columns c ON c.object_id=k.object_id AND c.column_id=k.column_id
        WHERE k.object_id=i.object_id AND k.index_id=i.index_id AND k.key_ordinal>0 AND c.name IN(N'SiteCode',N'OrderNo'))=2)
  CREATE UNIQUE INDEX UX_FVN_ProductionOrder_Site_OrderNo ON MES.FVN_ProductionOrder(SiteCode,OrderNo);

 DECLARE @Name sysname=N'MES.usp_FVN_ProductionOrder_CreateFromPlan',@Def nvarchar(max),@i int;
 SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
 IF @Def IS NULL THROW 64804,'Khong doc duoc SP.',1;
 IF CHARINDEX(N'/*M441*/',@Def)=0
 BEGIN
  DECLARE @Old1 nvarchar(400)=N'IF NULLIF(LTRIM(RTRIM(@OrderNo)),N'''') IS NULL THROW 53410,''OrderNo is required.'',1;';
  DECLARE @Old2 nvarchar(400)=N'IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND OrderNo=@OrderNo)';
  IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old1,N'')))<>DATALENGTH(@Old1)
   OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old2,N'')))<>DATALENGTH(@Old2)
   THROW 64805,'Anchor khong khop. Khong sua gi.',1;
  DECLARE @New2 nvarchar(max)=N'/*M441*/
   IF NULLIF(LTRIM(RTRIM(@OrderNo)),N'''') IS NULL
   BEGIN
    DECLARE @NoPrefix nvarchar(40)=CONCAT(CONVERT(char(6),@PlanDate,12),N''-'',@LotLine,N''-''),@NoSeq int,@NoLock int,@NoRes nvarchar(255);
    SET @NoRes=CONCAT(N''FVN_ORDERNO:'',@Site,N'':'',@NoPrefix);
    EXEC @NoLock=sys.sp_getapplock @Resource=@NoRes,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=10000;
    IF @NoLock<0 THROW 53433,''Cannot lock order numbering, retry.'',1;
    SELECT @NoSeq=ISNULL(MAX(TRY_CONVERT(int,SUBSTRING(OrderNo,LEN(@NoPrefix)+1,10))),0)+1
     FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND OrderNo LIKE @NoPrefix+N''%'';
    SET @OrderNo=@NoPrefix+CASE WHEN @NoSeq<1000 THEN RIGHT(CONCAT(N''00'',@NoSeq),3) ELSE CONVERT(nvarchar(10),@NoSeq) END;
   END;
   '+@Old2;

  IF OBJECT_ID(N'MES.FVN_ModuleBackup_441',N'U') IS NULL
   CREATE TABLE MES.FVN_ModuleBackup_441(ObjectName sysname NOT NULL PRIMARY KEY,OriginalDefinition nvarchar(max) NOT NULL);
  DELETE MES.FVN_ModuleBackup_441 WHERE ObjectName=@Name;
  INSERT MES.FVN_ModuleBackup_441 VALUES(@Name,@Def);

  SET @Def=REPLACE(REPLACE(@Def,@Old1,N''),@Old2,@New2);
  IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
  BEGIN
   SET @i=CHARINDEX(N'CREATE',@Def);
   WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
    SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
   IF @i=0 THROW 64806,'Khong tim thay header.',1;
   SET @Def=STUFF(@Def,@i,6,N'ALTER');
  END;
  EXEC sys.sp_executesql @Def;
 END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='441')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('441',N'ProductionOrder auto OrderNo');
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
