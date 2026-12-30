/* Trả hai SP về bản trước 445 (vẫn giữ 442). Chạy ngay nếu cần: bản backup không gồm các vá làm sau 445. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64960,'Sai database.',1;
IF (SELECT COUNT(*) FROM MES.FVN_ModuleBackup_445)<>2 THROW 64961,'Thieu backup.',1;
DECLARE @Def nvarchar(max),@i int,@Name sysname=N'';
BEGIN TRANSACTION;
WHILE 1=1
BEGIN
 SELECT TOP(1) @Name=ObjectName,@Def=OriginalDefinition FROM MES.FVN_ModuleBackup_445 WHERE ObjectName>@Name ORDER BY ObjectName;
 IF @@ROWCOUNT=0 BREAK;
 IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
 BEGIN
  SET @i=CHARINDEX(N'CREATE',@Def);
  WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
   SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
  SET @Def=STUFF(@Def,@i,6,N'ALTER');
 END;
 EXEC sys.sp_executesql @Def;
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='445' AND MigrationName=N'Require started order';
COMMIT;
