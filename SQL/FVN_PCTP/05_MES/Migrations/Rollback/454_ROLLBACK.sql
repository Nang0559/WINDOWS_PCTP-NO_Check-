/* Khôi phục SP gốc. Giữ bảng xác nhận (lịch sử) và mọi giao dịch tiêu hao đã ghi. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 65340,N'Sai database.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 IF OBJECT_ID(N'MES.FVN_ModuleBackup_454',N'U') IS NOT NULL
    AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='454')
 BEGIN
  DECLARE @Name sysname,@Def nvarchar(max),@Patched nvarchar(max),@i int;
  SELECT @Name=ObjectName,@Def=OriginalDefinition,@Patched=PatchedDefinition FROM MES.FVN_ModuleBackup_454;
  IF ISNULL(OBJECT_DEFINITION(OBJECT_ID(@Name)),N'')<>ISNULL(@Patched,N'')
   THROW 65341,N'SP đã được vá tiếp sau 454; không rollback tự động.',1;
  SET @i=CHARINDEX(N'CREATE',@Def);
  WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
   SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
  IF @i=0 THROW 65342,N'Không tìm thấy header.',1;
  SET @Def=STUFF(@Def,@i,6,N'ALTER');
  EXEC sys.sp_executesql @Def;
  DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='454';
 END;
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
/* Các SP Check/Confirm/Assert và view được giữ lại (vô hại, C# vẫn gọi Check). */
