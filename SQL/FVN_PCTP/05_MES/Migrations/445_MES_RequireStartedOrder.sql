/* 445: SQL chỉ cho tạo LOT / hoàn thành công đoạn khi lệnh đã START (WorkflowStatusCode=20).
   Vá trên định nghĩa đang chạy (giữ bản vá M442), có backup. Test trên FVN_PCTP_QA trước. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64950,'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 64951,'Session dang co transaction mo.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='444' AND MigrationName=N'ConsumeScanPolicy') THROW 64952,'Can migration 444 truoc.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='445' AND MigrationName<>N'Require started order') THROW 64953,'So 445 da duoc dung.',1;

BEGIN TRY
 BEGIN TRANSACTION;
 IF OBJECT_ID(N'MES.FVN_ModuleBackup_445',N'U') IS NULL
  CREATE TABLE MES.FVN_ModuleBackup_445(ObjectName sysname NOT NULL PRIMARY KEY,OriginalDefinition nvarchar(max) NOT NULL);

 DECLARE @T TABLE(Name sysname,Anchor nvarchar(200),OrderVar nvarchar(40));
 INSERT @T VALUES
  (N'MES.usp_FVN_ProductionLot_Create',N'IF @Status NOT IN(''RELEASED'',''RUNNING'') THROW 53422,',N'@ProductionOrderId'),
  (N'MES.usp_FVN_ProductionOperation_Complete',N'IF @OrderStatus NOT IN(''RELEASED'',''RUNNING'') THROW 53433,',N'@OrderId');
 DECLARE @Name sysname,@Anchor nvarchar(200),@Var nvarchar(40),@Def nvarchar(max),@i int;
 WHILE EXISTS(SELECT 1 FROM @T)
 BEGIN
  SELECT TOP(1) @Name=Name,@Anchor=Anchor,@Var=OrderVar FROM @T;
  SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
  IF @Def IS NULL THROW 64954,'Khong doc duoc SP.',1;
  IF EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=OBJECT_ID(@Name) AND (uses_ansi_nulls=0 OR uses_quoted_identifier=0))
   THROW 64955,'SP dung SET option khac. Khong sua gi.',1;
  IF CHARINDEX(N'/*M445*/',@Def)=0
  BEGIN
   IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Anchor,N'')))<>DATALENGTH(@Anchor) THROW 64956,'Anchor khong khop. Khong sua gi.',1;
   DELETE MES.FVN_ModuleBackup_445 WHERE ObjectName=@Name;
   INSERT MES.FVN_ModuleBackup_445 VALUES(@Name,@Def);
   SET @Def=REPLACE(@Def,@Anchor,N'IF /*M445*/ NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WHERE ProductionOrderId='+@Var
    +N' AND WorkflowStatusCode=20) THROW 64957,N''Lệnh chưa START (hoặc đã dừng/đóng).'',1;
  '+@Anchor);
   IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
   BEGIN
    SET @i=CHARINDEX(N'CREATE',@Def);
    WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
     SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
    IF @i=0 THROW 64958,'Khong tim thay header.',1;
    SET @Def=STUFF(@Def,@i,6,N'ALTER');
   END;
   EXEC sys.sp_executesql @Def;
  END;
  DELETE @T WHERE Name=@Name;
 END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='445')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('445',N'Require started order');
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
