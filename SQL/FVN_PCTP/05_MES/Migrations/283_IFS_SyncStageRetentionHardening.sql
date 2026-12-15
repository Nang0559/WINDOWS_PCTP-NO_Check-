/*
 Migration 283: tăng độ an toàn cho dọn staging IFS (282). NON-DESTRUCTIVE: không xóa dữ liệu, không bật chính sách.
   1. IFS.FVN_SyncStageRetentionPolicy.ApprovedByLogin  - login thật (ORIGINAL_LOGIN) của người duyệt; ApprovedBy chỉ là tên khai báo.
   2. IFS.FVN_SyncStageRetentionPolicyAudit              - nhật ký bất biến mỗi lần duyệt (phiên bản, tham số, người duyệt, login, thời điểm);
                                                           bảng chính sách chỉ giữ giá trị hiện tại nên trước đây mất lịch sử duyệt.
   3. IFS.usp_FVN_SyncStageRetention_Approve             - ghi login + nhật ký trong cùng một giao dịch.
   4. IFS.usp_FVN_SyncStage_Purge                        - xóa thật (@DryRun=0) chỉ chạy khi có một lần @DryRun=1 COMPLETED trong 48 giờ
                                                           với ĐÚNG phiên bản chính sách hiện tại (đổi chính sách thì phải dry-run lại).
 Hành vi còn lại của 282 giữ nguyên. Cần 282. THROW 62970-62973. SQL Server 2016 RTM compatible. Re-runnable.
 Rollback: Rollback/283_ROLLBACK.sql (trả hai procedure về bản 282; nhật ký duyệt bị xóa cùng bảng).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62972,N'Migration 283 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='282') THROW 62973,N'Cần áp dụng migration 282 trước migration 283.',1;
GO
IF COL_LENGTH(N'IFS.FVN_SyncStageRetentionPolicy',N'ApprovedByLogin') IS NULL
    ALTER TABLE IFS.FVN_SyncStageRetentionPolicy ADD ApprovedByLogin nvarchar(128) NULL;
GO
IF OBJECT_ID(N'IFS.FVN_SyncStageRetentionPolicyAudit',N'U') IS NULL
BEGIN
    CREATE TABLE IFS.FVN_SyncStageRetentionPolicyAudit
    (
        AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_SyncStageRetentionPolicyAudit PRIMARY KEY,
        ApprovedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_SyncStageRetentionPolicyAudit_At DEFAULT SYSUTCDATETIME(),
        PolicyVersion int NOT NULL,
        KeepLatestAppliedBatchesPerEntity int NOT NULL,
        MinAgeDays int NOT NULL,
        ApprovedBy nvarchar(100) NOT NULL,
        ApprovedByLogin nvarchar(128) NOT NULL,
        Note nvarchar(400) NULL
    );
END;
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
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Version int;
        UPDATE IFS.FVN_SyncStageRetentionPolicy
           SET IsEnabled=1,KeepLatestAppliedBatchesPerEntity=@KeepLatestAppliedBatchesPerEntity,MinAgeDays=@MinAgeDays,
               PolicyVersion=PolicyVersion+1,ApprovedBy=LTRIM(RTRIM(@ApprovedBy)),ApprovedByLogin=ORIGINAL_LOGIN(),
               ApprovedAtUtc=SYSUTCDATETIME(),Note=@Note,
               @Version=PolicyVersion+1
         WHERE PolicyId=1;
        IF @Version IS NULL THROW 62971,N'Thiếu dòng chính sách IFS.FVN_SyncStageRetentionPolicy.',1;
        INSERT IFS.FVN_SyncStageRetentionPolicyAudit(PolicyVersion,KeepLatestAppliedBatchesPerEntity,MinAgeDays,ApprovedBy,ApprovedByLogin,Note)
        VALUES(@Version,@KeepLatestAppliedBatchesPerEntity,@MinAgeDays,LTRIM(RTRIM(@ApprovedBy)),ORIGINAL_LOGIN(),@Note);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
    SELECT PolicyId,IsEnabled,KeepLatestAppliedBatchesPerEntity,MinAgeDays,MaxRowsPerRun,ChunkRows,PolicyVersion,ApprovedBy,ApprovedByLogin,ApprovedAtUtc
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
        IF @DryRun=0 AND NOT EXISTS
           (SELECT 1 FROM IFS.FVN_SyncStagePurgeRun d
             WHERE d.IsDryRun=1 AND d.Status='COMPLETED' AND d.PolicyVersion=@Version
               AND d.FinishedAtUtc>=DATEADD(HOUR,-48,SYSUTCDATETIME()))
        BEGIN
            SET @Reason=N'Chưa có dry-run COMPLETED trong 48 giờ với đúng phiên bản chính sách hiện tại; chạy @DryRun=1 và xem kết quả trước.';
            UPDATE IFS.FVN_SyncStagePurgeRun SET Status='BLOCKED',BlockReason=@Reason,FinishedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;
            THROW 62970,@Reason,1;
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='283')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('283',N'IFS stage retention hardening: approver login, approval audit, fresh dry-run gate');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='283';
GO
