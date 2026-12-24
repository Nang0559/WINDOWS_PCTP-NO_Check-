/* Rollback 406: khôi phục định nghĩa thủ tục từ bản sao lưu. Cột đã nới giữ nguyên (thu hẹp có thể mất dữ liệu).
   Phải deploy lại bản ứng dụng cũ (guard 120) nếu cần. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
BEGIN TRANSACTION;
DECLARE @Def nvarchar(max),@Pos int,@Q int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT b.DefinitionBefore FROM MES.FVN_QrProcWiden406Backup b
    WHERE b.BackupId IN(SELECT MIN(BackupId) FROM MES.FVN_QrProcWiden406Backup GROUP BY ObjectName);
OPEN c; FETCH NEXT FROM c INTO @Def;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @Pos=CHARINDEX(N'CREATE',@Def);
    WHILE @Pos>0
    BEGIN
        SET @Q=@Pos+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @Pos=CHARINDEX(N'CREATE',@Def,@Pos+6);
    END;
    IF @Pos>0 SET @Def=STUFF(@Def,@Pos,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
    FETCH NEXT FROM c INTO @Def;
END;
CLOSE c; DEALLOCATE c;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='406';
COMMIT TRANSACTION;
GO
