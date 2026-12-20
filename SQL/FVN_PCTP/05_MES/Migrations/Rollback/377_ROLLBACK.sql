/* Rollback 377: khôi phục định nghĩa thủ tục từ MES.FVN_QrProcWiden377Backup (bản cũ nhất của từng thủ tục).
   CẢNH BÁO: sau khi các thủ tục quay về tham số hẹp, QR v3 dài hơn 120/500 ký tự bị cắt âm thầm; chỉ dùng khi chưa phát hành tem v3. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66720,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_QrProcWiden377Backup',N'U') IS NULL THROW 66721,N'Không có bảng sao lưu 377.',1;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Name nvarchar(300),@Def nvarchar(max),@Pos int;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT b.ObjectName,b.DefinitionBefore FROM MES.FVN_QrProcWiden377Backup b
        WHERE b.BackupId=(SELECT MIN(x.BackupId) FROM MES.FVN_QrProcWiden377Backup x WHERE x.ObjectName=b.ObjectName);
    OPEN c; FETCH NEXT FROM c INTO @Name,@Def;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Pos=CHARINDEX(N'CREATE PROCEDURE',UPPER(@Def));
        IF @Pos>0 SET @Def=STUFF(@Def,@Pos,6,N'ALTER');
        ELSE BEGIN SET @Pos=CHARINDEX(N'CREATE PROC',UPPER(@Def)); IF @Pos>0 SET @Def=STUFF(@Def,@Pos,6,N'ALTER'); END;
        EXEC sys.sp_executesql @Def;
        FETCH NEXT FROM c INTO @Name,@Def;
    END;
    CLOSE c; DEALLOCATE c;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='377';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
