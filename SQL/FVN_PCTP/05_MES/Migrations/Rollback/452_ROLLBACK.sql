/* Rollback 452: khôi phục đúng định nghĩa đã sao lưu. KHÔNG xóa / sửa dữ liệu nhu cầu, chứng từ.  */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64750, N'Chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '452')
BEGIN PRINT N'Migration 452 chưa áp dụng; bỏ qua.'; RETURN; END;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @p int;

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '452' AND ObjectName = N'MES.usp_FVN_GenerateComponentDemand';
    IF @def IS NULL THROW 64751, N'Không có bản sao lưu của MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64752, N'Không nhận diện được header MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '452' AND ObjectName = N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy';
    IF @def IS NULL THROW 64751, N'Không có bản sao lưu của MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64752, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '452';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
