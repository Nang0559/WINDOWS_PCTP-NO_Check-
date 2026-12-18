/* Rollback 367: gỡ guard 63966 khỏi usp_FVN_HandlingUnitOperation_Post (đoạn nằm giữa /*367-BEGIN*/ và /*367-END*/). */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 64750,N'Rollback 367 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367') RETURN;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a int, @b int, @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post'));
IF @d IS NULL THROW 64751,N'Thiếu MES.usp_FVN_HandlingUnitOperation_Post.',1;
SET @a=CHARINDEX(N'/*367-BEGIN*/',@d); SET @b=CHARINDEX(N'/*367-END*/',@d);
IF @a=0 OR @b<=@a THROW 64752,N'Không tìm thấy đoạn guard 367.',1;
SET @d=STUFF(@d,@a,@b+LEN(N'/*367-END*/')-@a,N'');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='367';
COMMIT TRANSACTION;
