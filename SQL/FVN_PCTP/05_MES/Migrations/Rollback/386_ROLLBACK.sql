/* Rollback 386: khôi phục PackageBuild, VoucherCartons, LabelPrint_Request từ MES.FVN_Backup386 và gỡ PackagePlan + cột LabelId mới.
   Fail-closed: chặn xóa cột LabelId nếu đã có dữ liệu trên FVN_ProductionOutputPalletVoucher hoặc FVN_ProductionOutputPallet. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67090,N'Rollback 386 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='386')
    THROW 67091,N'Migration 386 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_Backup386',N'U') IS NULL
    THROW 67092,N'Thiếu bảng sao lưu MES.FVN_Backup386; không thể khôi phục.',1;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'LabelId') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher WHERE LabelId IS NOT NULL)
    THROW 67093,N'ROLLBACK BLOCKED: FVN_ProductionOutputPalletVoucher.LabelId đã có dữ liệu. Dùng forward-fix.',1;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPallet',N'LabelId') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet WHERE LabelId IS NOT NULL)
    THROW 67094,N'ROLLBACK BLOCKED: FVN_ProductionOutputPallet.LabelId đã có dữ liệu. Dùng forward-fix.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Name nvarchar(300),@Def nvarchar(max),@Up nvarchar(max),@p int,@q int,@found int;
    DECLARE rc386 CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName,DefinitionBefore FROM MES.FVN_Backup386 ORDER BY ObjectName;
    OPEN rc386; FETCH NEXT FROM rc386 INTO @Name,@Def;
    WHILE @@FETCH_STATUS=0
    BEGIN
        IF OBJECT_ID(@Name) IS NOT NULL AND @Def IS NOT NULL
        BEGIN
            SET @Up=UPPER(@Def); SET @p=1; SET @found=0;
            WHILE 1=1
            BEGIN
                SET @p=CHARINDEX(N'CREATE',@Up,@p);
                IF @p=0 BREAK;
                SET @q=@p+6;
                WHILE SUBSTRING(@Up,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
                IF SUBSTRING(@Up,@q,4)=N'PROC' BEGIN SET @found=@p; BREAK; END;
                SET @p+=6;
            END;
            IF @found>0 SET @Def=STUFF(@Def,@found,6,N'ALTER');
            EXEC sys.sp_executesql @Def;
        END;
        FETCH NEXT FROM rc386 INTO @Name,@Def;
    END;
    CLOSE rc386; DEALLOCATE rc386;

    IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionOutput_PackagePlan;

    IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_OutputPallet_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPallet'))
        DROP INDEX UX_FVN_OutputPallet_LabelId ON MES.FVN_ProductionOutputPallet;
    IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_OutputVoucher_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher'))
        DROP INDEX UX_FVN_OutputVoucher_LabelId ON MES.FVN_ProductionOutputPalletVoucher;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_OutputPallet_LabelIdentity')
        ALTER TABLE MES.FVN_ProductionOutputPallet DROP CONSTRAINT FK_FVN_OutputPallet_LabelIdentity;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_OutputVoucher_LabelIdentity')
        ALTER TABLE MES.FVN_ProductionOutputPalletVoucher DROP CONSTRAINT FK_FVN_OutputVoucher_LabelIdentity;
    IF COL_LENGTH(N'MES.FVN_ProductionOutputPallet',N'LabelId') IS NOT NULL
        ALTER TABLE MES.FVN_ProductionOutputPallet DROP COLUMN LabelId;
    IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'LabelId') IS NOT NULL
        ALTER TABLE MES.FVN_ProductionOutputPalletVoucher DROP COLUMN LabelId;

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='386';
    COMMIT TRANSACTION;
    SELECT N'386 rollback complete; MES.FVN_Backup386 retained for audit.' AS Result;
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local','rc386')>=0 CLOSE rc386;
    IF CURSOR_STATUS('local','rc386')>-3 DEALLOCATE rc386;
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
