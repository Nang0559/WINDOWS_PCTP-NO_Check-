/* Rollback 380: tạo lại MODULE (trigger/view/proc/function) từ MES.FVN_Purge379Backup. BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66800,N'Rollback 380 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='380') THROW 66801,N'Migration 380 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NULL THROW 66802,N'Thiếu MES.FVN_Purge379Backup.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @n nvarchar(300),@d nvarchar(max),@k nvarchar(12);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName,ObjectKind,DefinitionBefore FROM MES.FVN_Purge379Backup
        WHERE DefinitionBefore IS NOT NULL AND ObjectKind<>N'table'
        ORDER BY CASE ObjectKind WHEN N'function' THEN 1 WHEN N'proc' THEN 2 WHEN N'view' THEN 3 ELSE 4 END,BackupId;
    OPEN c; FETCH NEXT FROM c INTO @n,@k,@d;
    WHILE @@FETCH_STATUS=0
    BEGIN
        IF OBJECT_ID(@n) IS NULL BEGIN TRY EXEC sys.sp_executesql @d; END TRY BEGIN CATCH PRINT N'Không tạo lại được '+@n+N': '+ERROR_MESSAGE(); END CATCH;
        FETCH NEXT FROM c INTO @n,@k,@d;
    END;
    CLOSE c; DEALLOCATE c;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='380';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
