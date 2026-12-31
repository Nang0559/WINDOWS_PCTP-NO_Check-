/* Rollback 449: gỡ 3 đoạn vá và thủ tục Sync. Không hoàn lại dòng NO_TRACK_LEAF đã tạo (dữ liệu hợp lệ theo 198). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64515, N'Chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '449') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @p int, @e int, @n sysname;

    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Open'));
    SET @p = CHARINDEX(N'EXEC MES.usp_FVN_ComponentDemand_SyncNoTrack', @def);
    SET @e = CHARINDEX(N'@Quiet=1;', @def, @p);
    IF @p = 0 OR @e = 0 THROW 64516, N'Review_Open đã bị sửa; rollback tay.', 1;
    SET @def = STUFF(@def, @p, @e + 9 - @p, N'');
    SET @def = REPLACE(@def, N'/* 449: đồng bộ NO_TRACK đã chạy trước transaction */', N'INSERT @NtApplied EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy @ProductionPlanLineId=@ProductionPlanLineId,@ActorCode=@ActorCode,@Apply=1;');
    SET @def = STUFF(@def, PATINDEX(N'%CREATE%PROC%', @def), 6, N'ALTER');
    EXEC (@def);

    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Cancel'));
    SET @p = CHARINDEX(N'/* 449:', @def);
    SET @e = CHARINDEX(N'END CATCH;', @def, @p);
    IF @p = 0 OR @e = 0 THROW 64517, N'Cancel đã bị sửa; rollback tay.', 1;
    SET @def = STUFF(@def, @p, @e + 10 - @p, N'');
    SET @def = STUFF(@def, PATINDEX(N'%CREATE%PROC%', @def), 6, N'ALTER');
    EXEC (@def);

    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify'));
    SET @def = REPLACE(@def, N'WHEN x.TrackingMode = ''NO_TRACK'' THEN ''NO_TRACK_WAREHOUSE''
             ', N'');
    SET @def = STUFF(@def, PATINDEX(N'%CREATE%PROC%', @def), 6, N'ALTER');
    EXEC (@def);

    DROP PROCEDURE MES.usp_FVN_ComponentDemand_SyncNoTrack;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '449';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
