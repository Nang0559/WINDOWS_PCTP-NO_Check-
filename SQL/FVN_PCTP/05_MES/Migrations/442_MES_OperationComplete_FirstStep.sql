/* 442: usp_FVN_ProductionOperation_Complete dang coi "SequenceNo>1" la "co cong doan truoc".
   Routing danh so 10,20,... nen cong doan dau tien bi doi handoff (THROW 53444).
   Sua: xet co cong doan active nao co SequenceNo nho hon hay khong.
   Va tren dinh nghia dang chay, co backup. Khong sua du lieu. CHUA CHAY: test FVN_PCTP_QA truoc. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64830,'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 64831,'Session dang co transaction mo.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='442' AND MigrationName<>N'OperationComplete first step')
 THROW 64832,'So 442 da duoc dung.',1;

BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Name sysname=N'MES.usp_FVN_ProductionOperation_Complete',@Def nvarchar(max),@i int;
 SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
 IF @Def IS NULL THROW 64833,'Khong doc duoc SP.',1;
 IF EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=OBJECT_ID(@Name) AND (uses_ansi_nulls=0 OR uses_quoted_identifier=0))
  THROW 64834,'SP dung SET option khac. Khong sua gi.',1;
 IF CHARINDEX(N'/*M442*/',@Def)=0
 BEGIN
  DECLARE @Old nvarchar(40)=N'IF @Seq>1';
  IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))<>2*DATALENGTH(@Old)
   THROW 64835,'Anchor khong khop. Khong sua gi.',1;

  IF OBJECT_ID(N'MES.FVN_ModuleBackup_442',N'U') IS NULL
   CREATE TABLE MES.FVN_ModuleBackup_442(ObjectName sysname NOT NULL PRIMARY KEY,OriginalDefinition nvarchar(max) NOT NULL);
  DELETE MES.FVN_ModuleBackup_442 WHERE ObjectName=@Name;
  INSERT MES.FVN_ModuleBackup_442 VALUES(@Name,@Def);

  SET @Def=REPLACE(@Def,@Old,
   N'IF /*M442*/ EXISTS(SELECT 1 FROM MES.FVN_ProductionRoutingStep p442 WHERE p442.RoutingId=@RoutingId AND p442.IsActive=1 AND p442.SequenceNo<@Seq)');
  IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
  BEGIN
   SET @i=CHARINDEX(N'CREATE',@Def);
   WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
    SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
   IF @i=0 THROW 64836,'Khong tim thay header.',1;
   SET @Def=STUFF(@Def,@i,6,N'ALTER');
  END;
  EXEC sys.sp_executesql @Def;
 END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='442')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('442',N'OperationComplete first step');
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;

/* Kiem tra them: thu tuc / trigger khac con gia dinh cong doan dau = 1 */
SELECT OBJECT_SCHEMA_NAME(object_id) SchemaName,OBJECT_NAME(object_id) ObjectName
FROM sys.sql_modules
WHERE definition LIKE N'%Seq>1%' OR definition LIKE N'%SequenceNo>1%' OR definition LIKE N'%SequenceNo=1%';
