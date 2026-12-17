-- Khôi phục định nghĩa các module đã vá bởi 351 từ MES.FVN_QrReaderSweepBackup.
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65150,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_QrReaderSweepBackup',N'U') IS NULL THROW 65151,N'Không có bảng sao lưu 351.',1;
DECLARE @n sysname,@d nvarchar(max),@pos int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ModuleName,DefinitionBefore FROM MES.FVN_QrReaderSweepBackup;
OPEN c; FETCH NEXT FROM c INTO @n,@d;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@d,400)));
    IF @pos=0 BEGIN SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@d,400))); IF @pos>0 SET @d=STUFF(@d,@pos,6,N'ALTER'); END;
    EXEC sys.sp_executesql @d;
    FETCH NEXT FROM c INTO @n,@d;
END;
CLOSE c; DEALLOCATE c;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='351';
GO
