SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 68442,N'Rollback 413B chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413B')
 THROW 68445,N'Migration 413B chưa được ghi nhận; không rollback.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitLabel',N'V'));
 DECLARE @old nvarchar(200)=N'CONVERT(nvarchar(20),CONVERT(bigint,c2.PackedQty))';
 DECLARE @new nvarchar(200)=N'FORMAT(c2.PackedQty,N''0.######'',N''en-US'')';
 IF @d IS NULL THROW 68443,N'Thiếu MES.vw_FVN_HandlingUnitLabel; không thể rollback 413B.',1;
 IF CHARINDEX(@old,@d)=0
 BEGIN
  IF CHARINDEX(@new,@d)=0 THROW 68444,N'View không khớp định nghĩa của migration 413B; dừng rollback.',1;
  SET @d=REPLACE(@d,@new,@old);
  DECLARE @h int=PATINDEX(N'%CREATE%VIEW%',LEFT(@d,400));
  IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
  EXEC sys.sp_executesql @d;
 END;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='413B';
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
