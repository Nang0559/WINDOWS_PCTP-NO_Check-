/* Rollback 455: trả trigger về định nghĩa trước 455. Chạy lại được.
   Không sửa dữ liệu: tiêu hao một phần đã ghi và tem lẻ đã in vẫn giữ nguyên. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 65530,N'Sai database.',1;
BEGIN TRY
BEGIN TRANSACTION;
DECLARE @Id int=OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR'),
 @Def nvarchar(max),@Patched nvarchar(max),@i int,@next nvarchar(40);
IF @Id IS NULL THROW 65531,N'Không thấy trigger lifecycle.',1;
IF CHARINDEX(N'/*M455',OBJECT_DEFINITION(@Id))>0
BEGIN
 IF OBJECT_ID(N'MES.FVN_ModuleBackup_455',N'U') IS NULL THROW 65532,N'Không có bản sao lưu 455.',1;
 EXEC sys.sp_executesql N'SELECT @d=OriginalDefinition,@p=PatchedDefinition FROM MES.FVN_ModuleBackup_455;',
  N'@d nvarchar(max) OUTPUT,@p nvarchar(max) OUTPUT',@d=@Def OUTPUT,@p=@Patched OUTPUT;
 IF @Def IS NULL OR ISNULL(@Patched,N'')<>OBJECT_DEFINITION(@Id)
  THROW 65533,N'Trigger đã được sửa tiếp sau 455; không rollback tự động.',1;
 SET @i=CHARINDEX(N'CREATE',@Def);
 WHILE @i>0
 BEGIN
  SET @next=LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,40),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' '));
  IF @next LIKE N'TRIGGER%' BREAK;
  SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
 END;
 IF @i=0 THROW 65534,N'Không tìm thấy header.',1;
 SET @Def=STUFF(@Def,@i,6,N'ALTER');
 EXEC sys.sp_executesql @Def;
 EXEC sys.sp_executesql N'DELETE MES.FVN_ModuleBackup_455;';
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='455' AND MigrationName=N'Allow partial WIP consume';
COMMIT;
PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
GO
