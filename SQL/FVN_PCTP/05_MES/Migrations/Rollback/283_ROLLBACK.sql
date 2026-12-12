/* Rollback 283: trả IFS.usp_FVN_SyncStageRetention_Approve và IFS.usp_FVN_SyncStage_Purge về bản của migration 282,
   xóa bảng nhật ký duyệt và cột ApprovedByLogin. Nhật ký duyệt bị mất; xuất ra trước nếu cần giữ. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62972,N'Rollback 283 chỉ chạy trong FVN_PCTP.',1;
GO
ALTER PROCEDURE IFS.usp_FVN_SyncStageRetention_Approve
    @KeepLatestAppliedBatchesPerEntity int,
    @MinAgeDays int,
    @ApprovedBy nvarchar(100),
    @Note nvarchar(400)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ApprovedBy)),N'') IS NULL THROW 62963,N'ApprovedBy là bắt buộc (người chịu trách nhiệm dữ liệu).',1;
    IF @KeepLatestAppliedBatchesPerEntity<1 OR @MinAgeDays<7 THROW 62964,N'Giữ tối thiểu 1 batch mỗi entity và tối thiểu 7 ngày.',1;
    UPDATE IFS.FVN_SyncStageRetentionPolicy
       SET IsEnabled=1,KeepLatestAppliedBatchesPerEntity=@KeepLatestAppliedBatchesPerEntity,MinAgeDays=@MinAgeDays,
           PolicyVersion=PolicyVersion+1,ApprovedBy=LTRIM(RTRIM(@ApprovedBy)),ApprovedAtUtc=SYSUTCDATETIME(),Note=@Note
     WHERE PolicyId=1;
    SELECT PolicyId,IsEnabled,KeepLatestAppliedBatchesPerEntity,MinAgeDays,MaxRowsPerRun,ChunkRows,PolicyVersion,ApprovedBy,ApprovedAtUtc
    FROM IFS.FVN_SyncStageRetentionPolicy WHERE PolicyId=1;
END;
GO
ALTER PROCEDURE IFS.usp_FVN_SyncStage_Purge
    @DryRun bit=1,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET LOCK_TIMEOUT 10000;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 62965,N'ActorCode là bắt buộc.',1;

    DECLARE @Enabled bit,@Keep int,@Age int,@MaxRows int,@Chunk int,@Version int,@ApprovedBy nvarchar(100);
    SELECT @Enabled=IsEnabled,@Keep=KeepLatestAppliedBatchesPerEntity,@Age=MinAgeDays,@MaxRows=MaxRowsPerRun,@Chunk=ChunkRows,
           @Version=PolicyVersion,@ApprovedBy=ApprovedBy
    FROM IFS.FVN_SyncStageRetentionPolicy WHERE PolicyId=1;
    IF @Keep IS NULL THROW 62966,N'Thiếu dòng chính sách IFS.FVN_SyncStageRetentionPolicy.',1;

    DECLARE @RunId bigint,@Deleted bigint=0,@n int,@Step int,@Reason nvarchar(400);
    INSERT IFS.FVN_SyncStagePurgeRun(ExecutedBy,IsDryRun,Status,PolicyVersion,KeepLatest,MinAgeDays,MaxRows)
    VALUES(@ActorCode,@DryRun,'RUNNING',@Version,@Keep,@Age,@MaxRows);
    SET @RunId=SCOPE_IDENTITY();

    BEGIN TRY
        IF @DryRun=0 AND (@Enabled=0 OR @ApprovedBy IS NULL)
        BEGIN
            SET @Reason=N'Chính sách chưa được duyệt hoặc đang tắt; chỉ chạy được @DryRun=1.';
            UPDATE IFS.FVN_SyncStagePurgeRun SET Status='BLOCKED',BlockReason=@Reason,FinishedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;
            THROW 62967,@Reason,1;
        END;
        IF @DryRun=0 AND EXISTS(SELECT 1 FROM IFS.FVN_SyncBatch WHERE Status IN('RUNNING','STAGED'))
        BEGIN
            SET @Reason=N'Đang có batch đồng bộ RUNNING/STAGED; không dọn staging lúc đồng bộ.';
            UPDATE IFS.FVN_SyncStagePurgeRun SET Status='BLOCKED',BlockReason=@Reason,FinishedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;
            THROW 62968,@Reason,1;
        END;

        CREATE TABLE #Eligible(SyncBatchId bigint NOT NULL,EntityName varchar(30) NOT NULL,RowCnt bigint NOT NULL,PayloadBytes bigint NOT NULL,
                               PRIMARY KEY(SyncBatchId,EntityName));
        ;WITH applied AS
        (
            SELECT b.SyncBatchId,b.CompletedAtUtc FROM IFS.FVN_SyncBatch b WHERE b.Status='APPLIED' AND b.CompletedAtUtc IS NOT NULL
        ),
        perEntity AS
        (
            SELECT s.SyncBatchId,s.EntityName,COUNT_BIG(*) AS RowCnt,SUM(CONVERT(bigint,DATALENGTH(s.PayloadJson))) AS PayloadBytes
            FROM IFS.FVN_SyncStageRow s JOIN applied a ON a.SyncBatchId=s.SyncBatchId
            GROUP BY s.SyncBatchId,s.EntityName
        ),
        ranked AS
        (
            SELECT p.SyncBatchId,p.EntityName,p.RowCnt,p.PayloadBytes,a.CompletedAtUtc,
                   ROW_NUMBER() OVER(PARTITION BY p.EntityName ORDER BY a.CompletedAtUtc DESC,p.SyncBatchId DESC) AS rn
            FROM perEntity p JOIN applied a ON a.SyncBatchId=p.SyncBatchId
        )
        INSERT #Eligible(SyncBatchId,EntityName,RowCnt,PayloadBytes)
        SELECT r.SyncBatchId,r.EntityName,r.RowCnt,r.PayloadBytes
        FROM ranked r
        WHERE r.rn>@Keep
          AND r.CompletedAtUtc<DATEADD(DAY,-@Age,SYSUTCDATETIME())
          AND NOT EXISTS(SELECT 1 FROM IFS.FVN_SyncError e WHERE e.SyncBatchId=r.SyncBatchId);

        UPDATE IFS.FVN_SyncStagePurgeRun
           SET EligibleBatches=(SELECT COUNT(DISTINCT SyncBatchId) FROM #Eligible),
               EligibleRows=(SELECT ISNULL(SUM(RowCnt),0) FROM #Eligible),
               EligiblePayloadMB=(SELECT CONVERT(decimal(19,2),ISNULL(SUM(PayloadBytes),0)/1048576.0) FROM #Eligible)
         WHERE RunId=@RunId;

        IF @DryRun=0
        BEGIN
            WHILE @Deleted<@MaxRows
            BEGIN
                IF EXISTS(SELECT 1 FROM IFS.FVN_SyncBatch WHERE Status IN('RUNNING','STAGED'))
                BEGIN
                    UPDATE IFS.FVN_SyncStagePurgeRun
                       SET BlockReason=N'Dừng giữa chừng: batch đồng bộ mới bắt đầu (RUNNING/STAGED).' WHERE RunId=@RunId;
                    BREAK;
                END;
                SET @Step=CASE WHEN @MaxRows-@Deleted<@Chunk THEN CONVERT(int,@MaxRows-@Deleted) ELSE @Chunk END;
                BEGIN TRANSACTION;
                DELETE TOP (@Step) s
                FROM IFS.FVN_SyncStageRow s
                JOIN #Eligible e ON e.SyncBatchId=s.SyncBatchId AND e.EntityName=s.EntityName;
                SET @n=@@ROWCOUNT;
                COMMIT TRANSACTION;
                IF @n=0 BREAK;
                SET @Deleted+=@n;
                UPDATE IFS.FVN_SyncStagePurgeRun SET DeletedRows=@Deleted WHERE RunId=@RunId;
            END;
        END;

        UPDATE IFS.FVN_SyncStagePurgeRun SET Status='COMPLETED',FinishedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;

        SELECT r.RunId,r.IsDryRun,r.Status,r.PolicyVersion,r.KeepLatest,r.MinAgeDays,r.EligibleBatches,r.EligibleRows,r.EligiblePayloadMB,r.DeletedRows,r.BlockReason
        FROM IFS.FVN_SyncStagePurgeRun r WHERE r.RunId=@RunId;
        SELECT e.EntityName,COUNT(*) AS EligibleBatches,SUM(e.RowCnt) AS EligibleRows,
               CONVERT(decimal(19,2),SUM(e.PayloadBytes)/1048576.0) AS EligiblePayloadMB,
               MIN(e.SyncBatchId) AS OldestBatchId,MAX(e.SyncBatchId) AS NewestEligibleBatchId
        FROM #Eligible e GROUP BY e.EntityName ORDER BY e.EntityName;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        IF NOT EXISTS(SELECT 1 FROM IFS.FVN_SyncStagePurgeRun WHERE RunId=@RunId AND Status='BLOCKED')
            UPDATE IFS.FVN_SyncStagePurgeRun SET Status='FAILED',ErrorText=LEFT(ERROR_MESSAGE(),2000),FinishedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;
        THROW;
    END CATCH
END;
GO
IF OBJECT_ID(N'IFS.FVN_SyncStageRetentionPolicyAudit',N'U') IS NOT NULL DROP TABLE IFS.FVN_SyncStageRetentionPolicyAudit;
IF COL_LENGTH(N'IFS.FVN_SyncStageRetentionPolicy',N'ApprovedByLogin') IS NOT NULL
    ALTER TABLE IFS.FVN_SyncStageRetentionPolicy DROP COLUMN ApprovedByLogin;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='283';
GO
