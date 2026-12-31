/* Rollback 451: khôi phục đúng định nghĩa đã sao lưu. KHÔNG xóa / sửa dữ liệu nhu cầu, chứng từ. Nhu cầu đã bung giữ nguyên. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64650, N'Chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '451')
BEGIN PRINT N'Migration 451 chưa áp dụng; bỏ qua.'; RETURN; END;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '452')
    THROW 64690, N'Rollback 452 trước.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @p int;

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_GenerateComponentDemand';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_SyncNoTrack';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.usp_FVN_ComponentDemand_SyncNoTrack.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_SyncNoTrack.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_Reclassify';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.usp_FVN_ComponentDemand_Reclassify.', 1;
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_Reclassify.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.vw_FVN_ComponentDemandLineTrackingPolicy';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.vw_FVN_ComponentDemandLineTrackingPolicy.', 1;
    SET @p = PATINDEX(N'%CREATE%VIEW%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.vw_FVN_ComponentDemandLineTrackingPolicy.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = NULL;
    SELECT @def = Definition FROM MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack';
    IF @def IS NULL THROW 64651, N'Không có bản sao lưu của MES.tr_FVN_ComponentRequestLine_BlockNoTrack.', 1;
    SET @p = PATINDEX(N'%CREATE%TRIGGER%', @def);
    IF @p = 0 THROW 64652, N'Không nhận diện được header MES.tr_FVN_ComponentRequestLine_BlockNoTrack.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_ListNoTrackTree', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_ListNoTrackTree;
    /* Chỉ thu hẹp CHECK khi chưa phát sinh dòng NO_TRACK_EXPLODED; nếu đã có thì giữ nguyên (không sửa dữ liệu). */
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion WHERE Disposition = 'NO_TRACK_EXPLODED')
    BEGIN
        ALTER TABLE MES.FVN_ComponentDemandExpansion DROP CONSTRAINT CK_FVN_ComponentDemandExpansion_Disposition;
        ALTER TABLE MES.FVN_ComponentDemandExpansion WITH CHECK ADD CONSTRAINT CK_FVN_ComponentDemandExpansion_Disposition
            CHECK (Disposition IN ('BUY_LEAF', 'MAKE_TRACKED', 'VIRTUAL_EXPLODED', 'NO_TRACK_LEAF'));
    END
    ELSE PRINT N'Giữ CHECK có NO_TRACK_EXPLODED vì đã có dữ liệu. Màn hình C# cũ vẫn chạy được.';

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '451';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
