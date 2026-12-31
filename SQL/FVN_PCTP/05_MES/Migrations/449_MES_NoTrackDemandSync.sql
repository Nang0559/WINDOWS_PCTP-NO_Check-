/*
 Migration 449: đồng bộ nhu cầu NO_TRACK (kể cả sau khi hủy phiếu yêu cầu).
 KIỂM TRA số 449 chưa bị dùng trong MES.FVN_SchemaMigration / repo trước khi áp dụng.
 1. Thêm MES.usp_FVN_ComponentDemand_SyncNoTrack (preview/apply; bọc ApplyNoTrackPolicy 198; chặn dòng đã có lệnh SX).
 2. usp_FVN_ComponentDemandReview_Open (323): gọi Sync TRƯỚC transaction. Trước đây THROW 58722 rollback luôn NO_TRACK_LEAF.
 3. usp_FVN_ComponentRequest_Cancel (183): sau khi COMMIT hủy phiếu thì đồng bộ NO_TRACK.
 4. usp_FVN_ComponentDemand_Reclassify (195): dòng NO_TRACK không còn báo "phải hủy nhu cầu và sinh lại".
 Không xóa dữ liệu, không backfill. 2/3/4 vá theo điểm neo, lệch text thì dừng và rollback toàn bộ.
 THROW 64500-64519. SQL Server 2016. CHƯA CHẠY trên SQL Server: áp trên bản sao trước.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64500, N'Migration 449 chỉ chạy trong FVN_PCTP.', 1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN ('183','184','187','195','198','318','323')) <> 7
    THROW 64501, N'Cần đủ migration 183, 184, 187, 195, 198, 318, 323.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '449') RETURN;
IF OBJECT_ID(N'MES.FVN_ProductionOrder', N'U') IS NULL OR OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy', N'V') IS NULL
    THROW 64502, N'Thiếu bảng lệnh sản xuất hoặc view 318.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_SyncNoTrack', N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ComponentDemand_SyncNoTrack;
    EXEC (N'CREATE PROCEDURE MES.usp_FVN_ComponentDemand_SyncNoTrack
    @SiteCode nvarchar(30), @ProductionPlanLineId bigint, @ActorCode nvarchar(100),
    @Apply bit = 0, @Quiet bit = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'''') IS NULL OR @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
        THROW 64510, N''SiteCode, dòng kế hoạch và người thao tác là bắt buộc.'', 1;

    DECLARE @DemandId bigint;
    SELECT @DemandId = ComponentDemandId FROM MES.FVN_ComponentDemandHeader
    WHERE SiteCode = @SiteCode AND ProductionPlanLineId = @ProductionPlanLineId AND Status <> ''CANCELLED'';
    IF @DemandId IS NULL RETURN;

    /* Bảng phụ thuộc: đã có lệnh sản xuất (kéo theo LOT / order material) thì KHÔNG sửa demand. */
    DECLARE @HasOrder bit = CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ProductionOrder
                                              WHERE ProductionPlanLineId = @ProductionPlanLineId) THEN 1 ELSE 0 END;
    DECLARE @Write bit = CASE WHEN @Apply = 1 AND @HasOrder = 0 THEN 1 ELSE 0 END;
    DECLARE @Nt TABLE (ProductionPlanLineId bigint, ComponentDemandId bigint, ComponentDemandLineId bigint,
                       ComponentPartNo nvarchar(100), OldSupplyMode varchar(4), Action varchar(40), Applied bit);
    DECLARE @Lock nvarchar(100) = CONCAT(N''FVN_NOTRACK_SYNC:'', @DemandId), @Rc int;

    IF @Write = 1
    BEGIN
        EXEC @Rc = sys.sp_getapplock @Resource = @Lock, @LockMode = ''Exclusive'', @LockOwner = ''Session'', @LockTimeout = 10000;
        IF @Rc < 0 THROW 64511, N''Đang có phiên khác đồng bộ NO_TRACK cho nhu cầu này. Thử lại.'', 1;
    END;

    BEGIN TRY
        /* 198 tự bỏ qua: đã cấp, còn phiếu chưa hủy, có khai triển con, đã có NO_TRACK_LEAF. */
        INSERT @Nt EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy
            @ProductionPlanLineId = @ProductionPlanLineId, @ActorCode = @ActorCode, @Apply = @Write;
        IF @Write = 1
        BEGIN
            EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;
            EXEC sys.sp_releaseapplock @Resource = @Lock, @LockOwner = ''Session'';
        END;
    END TRY
    BEGIN CATCH
        IF @Write = 1 AND APPLOCK_MODE(''public'', @Lock, ''Session'') <> ''NoLock''
            EXEC sys.sp_releaseapplock @Resource = @Lock, @LockOwner = ''Session'';
        THROW;
    END CATCH;

    IF @Quiet = 1 RETURN;

    SELECT v.ComponentDemandLineId, v.ComponentPartNo,
           CASE WHEN v.NetRequiredQty - v.IssuedQty > 0 THEN v.NetRequiredQty - v.IssuedQty ELSE 0 END AS OutstandingQty,
           v.HasNoTrackLeaf,
           CONVERT(bit, CASE WHEN v.PolicyState = ''BLOCKS_REQUEST'' THEN 1 ELSE 0 END) AS BlocksRequest,
           CASE WHEN n.Applied = 1 THEN ''APPLIED''
                WHEN n.ComponentDemandLineId IS NULL AND v.HasNoTrackLeaf = 1 THEN ''READY''
                WHEN @HasOrder = 1 THEN ''BLOCKED_PRODUCTION_ORDER''
                WHEN n.ComponentDemandLineId IS NOT NULL THEN n.Action
                ELSE ''NOT_EFFECTIVE_AT_PLAN_DATE'' END AS Action
    FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy v
    LEFT JOIN @Nt n ON n.ComponentDemandLineId = v.ComponentDemandLineId
    WHERE v.ComponentDemandId = @DemandId
      AND (v.TrackingModeToday = ''NO_TRACK'' OR v.TrackingModeAtPlanDate = ''NO_TRACK'')
    ORDER BY v.ComponentPartNo;
END');

    DECLARE @def nvarchar(max), @a nvarchar(1000), @b nvarchar(2000), @p int;

    /* ---- 2. Review_Open ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Open', N'P'));
    SET @a = N'INSERT @NtApplied EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy @ProductionPlanLineId=@ProductionPlanLineId,@ActorCode=@ActorCode,@Apply=1;';
    IF @def IS NULL OR CHARINDEX(@a, @def) = 0 OR CHARINDEX(@a, @def, CHARINDEX(@a, @def) + 1) > 0 OR CHARINDEX(N'BEGIN TRY', @def) = 0
        THROW 64503, N'Review_Open khác bản 323; vá tay.', 1;
    SET @def = REPLACE(@def, @a, N'/* 449: đồng bộ NO_TRACK đã chạy trước transaction */');
    SET @p = CHARINDEX(N'BEGIN TRY', @def);
    SET @def = STUFF(@def, @p, 0, N'EXEC MES.usp_FVN_ComponentDemand_SyncNoTrack @SiteCode=@SiteCode,@ProductionPlanLineId=@ProductionPlanLineId,@ActorCode=@ActorCode,@Apply=1,@Quiet=1;
  ');
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64504, N'Không đọc được định nghĩa Review_Open.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    /* ---- 3. Cancel ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Cancel', N'P'));
    SET @a = N'COMMIT TRANSACTION;';
    IF @def IS NULL OR CHARINDEX(@a, @def) = 0 OR CHARINDEX(@a, @def, CHARINDEX(@a, @def) + 1) > 0
        THROW 64505, N'ComponentRequest_Cancel khác bản 183; vá tay.', 1;
    SET @b = N'COMMIT TRANSACTION;
        /* 449: hủy phiếu đã xong; lỗi đồng bộ không được làm hỏng kết quả hủy (xem lại bằng CẬP NHẬT PHÂN LOẠI). */
        BEGIN TRY
            DECLARE @Line449 bigint;
            SELECT @Line449 = ProductionPlanLineId FROM MES.FVN_ComponentRequest WHERE ComponentRequestId = @ComponentRequestId;
            IF @Line449 IS NOT NULL
                EXEC MES.usp_FVN_ComponentDemand_SyncNoTrack @SiteCode = @SiteCode, @ProductionPlanLineId = @Line449,
                     @ActorCode = @CancelledBy, @Apply = 1, @Quiet = 1;
        END TRY
        BEGIN CATCH
            PRINT CONCAT(N''449: chưa đồng bộ được NO_TRACK: '', ERROR_MESSAGE());
        END CATCH;';
    SET @def = REPLACE(@def, @a, @b);
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64506, N'Không đọc được định nghĩa Cancel.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    /* ---- 4. Reclassify ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify', N'P'));
    SET @a = N'WHEN x.TrackingMode <> ''TRACKED'' THEN ''SKIPPED_REGENERATE_NEEDED''';
    IF @def IS NULL OR CHARINDEX(@a, @def) = 0 OR CHARINDEX(@a, @def, CHARINDEX(@a, @def) + 1) > 0
        THROW 64507, N'Reclassify khác bản 195; vá tay.', 1;
    SET @def = REPLACE(@def, @a, N'WHEN x.TrackingMode = ''NO_TRACK'' THEN ''NO_TRACK_WAREHOUSE''
             ' + @a);
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64508, N'Không đọc được định nghĩa Reclassify.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
        GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentDemand_SyncNoTrack TO MES_Operator;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('449', N'Sync NO_TRACK demand after request cancel; guard production orders');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '449';
GO
