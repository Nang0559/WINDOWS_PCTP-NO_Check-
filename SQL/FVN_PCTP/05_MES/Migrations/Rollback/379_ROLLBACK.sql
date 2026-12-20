/* Rollback 379: khôi phục 3 module đã sửa ('procedit') và trigger QR snapshot ('trigedit') và tạo lại MODULE đã xóa từ MES.FVN_Purge379Backup.
   BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC được (FVN_ProductionLabel*, FVN_ComponentPallet*): tạo lại từ migration 035/063 nếu cần. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66820,N'Rollback 379 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='379') THROW 66821,N'Migration 379 chưa được ghi nhận.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='380') THROW 66822,N'Rollback 380 trước khi rollback 379.',1;
IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NULL THROW 66823,N'Thiếu MES.FVN_Purge379Backup.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @n nvarchar(300),@d nvarchar(max),@k nvarchar(12),@pp int,@cp int;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName,ObjectKind,DefinitionBefore FROM MES.FVN_Purge379Backup
        WHERE DefinitionBefore IS NOT NULL AND ObjectKind<>N'table'
          AND (ObjectKind IN(N'procedit',N'trigedit') OR ObjectName IN(N'MES.tr_FVN_ProductionOperationExecution_LabelGate',
               N'MES.usp_FVN_ProductionLabel_Prepare',N'MES.usp_FVN_ProductionLabel_Print',N'MES.usp_FVN_ProductionLabel_Apply',
               N'MES.usp_FVN_ProductionLabel_Void',N'MES.usp_FVN_ComponentPO_PalletBuild',N'MES.usp_FVN_ComponentPO_PalletData',
               N'MES.usp_FVN_ComponentPO_PalletLabelLog',N'MES.usp_FVN_ComponentPallet_Lots'))
        ORDER BY CASE ObjectKind WHEN N'procedit' THEN 1 WHEN N'trigedit' THEN 1 WHEN N'proc' THEN 2 ELSE 3 END,BackupId;
    OPEN c; FETCH NEXT FROM c INTO @n,@k,@d;
    WHILE @@FETCH_STATUS=0
    BEGIN
        IF @k=N'procedit'
        BEGIN   -- module còn tồn tại: ALTER lại về bản trước 379
            SET @pp=PATINDEX(N'%[Pp][Rr][Oo][Cc]%',@d); SET @cp=PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee]%',@d);
            IF @cp>0 AND @cp<@pp SET @d=STUFF(@d,@cp,6,N'ALTER');
            EXEC sys.sp_executesql @d;
        END
        ELSE IF @k=N'trigedit'
        BEGIN   -- trigger QR snapshot: bỏ bản v3 rồi tạo lại đúng định nghĩa 296
            IF OBJECT_ID(@n,N'TR') IS NOT NULL EXEC(N'DROP TRIGGER '+@n);
            EXEC sys.sp_executesql @d;
        END
        ELSE IF OBJECT_ID(@n) IS NULL
            BEGIN TRY EXEC sys.sp_executesql @d; END TRY
            BEGIN CATCH PRINT N'Không tạo lại được '+@n+N' (có thể thiếu bảng đã xóa): '+ERROR_MESSAGE(); END CATCH;
        FETCH NEXT FROM c INTO @n,@k,@d;
    END;
    CLOSE c; DEALLOCATE c;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='379';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
