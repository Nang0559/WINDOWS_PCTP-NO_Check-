/*
 Ops/DataLifecycle_AgentJobs.sql  (KHÔNG phải migration; chạy một lần trên SQL Server instance bằng login có quyền sysadmin hoặc SQLAgentOperatorRole + owner job)

 Tạo 2 job SQL Server Agent cho kế hoạch dữ liệu 20 năm. Idempotent: nếu job cùng tên đã có thì xóa rồi tạo lại.
   1. "FVN_PCTP - DataGrowth capture (weekly)"       Chủ nhật 02:00  EXEC MES.usp_FVN_DataGrowth_Capture            (migration 281; ghi vài trăm dòng nhỏ)
   2. "FVN_PCTP - IFS stage purge DRY RUN (weekly)"  Chủ nhật 02:30  EXEC IFS.usp_FVN_SyncStage_Purge @DryRun=1     (migration 282/283; KHÔNG xóa gì)

 CỐ Ý KHÔNG tạo job xóa thật (@DryRun=0). Xóa thật là quyết định của chủ dữ liệu: duyệt chính sách bằng IFS.usp_FVN_SyncStageRetention_Approve,
 xem kết quả dry-run, rồi chạy tay @DryRun=0. Nếu sau đó muốn tự động, thêm job riêng và ghi vào nhật ký duyệt.
 Tuần một lần để biểu đồ tăng trưởng (view MES.vw_FVN_DataGrowthTrend) có hai điểm cách nhau >= 7 ngày sớm nhất.
 Chưa chạy trên SQL Server; viết từ đọc code. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
USE msdb;
GO
DECLARE @Db sysname=N'FVN_PCTP';
DECLARE @Owner sysname=SUSER_SNAME();
IF DB_ID(@Db) IS NULL THROW 63600,N'Không thấy database FVN_PCTP trên instance này.',1;

DECLARE @Jobs TABLE(JobName sysname,StepCmd nvarchar(max),StartTime int);
INSERT @Jobs(JobName,StepCmd,StartTime) VALUES
 (N'FVN_PCTP - DataGrowth capture (weekly)',     N'EXEC MES.usp_FVN_DataGrowth_Capture @Note=N''scheduled-weekly'';',               20000),
 (N'FVN_PCTP - IFS stage purge DRY RUN (weekly)',N'EXEC IFS.usp_FVN_SyncStage_Purge @DryRun=1,@ActorCode=N''agent-dryrun'';',       23000);

DECLARE @n sysname,@c nvarchar(max),@t int,@sched sysname;
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT JobName,StepCmd,StartTime FROM @Jobs;
OPEN cur; FETCH NEXT FROM cur INTO @n,@c,@t;
WHILE @@FETCH_STATUS=0
BEGIN
    IF EXISTS(SELECT 1 FROM dbo.sysjobs WHERE name=@n) EXEC dbo.sp_delete_job @job_name=@n,@delete_unused_schedule=1;
    SET @sched=@n+N' - schedule';
    EXEC dbo.sp_add_job @job_name=@n,@enabled=1,@owner_login_name=@Owner,@description=N'Kế hoạch dữ liệu 20 năm FVN_PCTP (xem DATA_LIFECYCLE_20_YEAR_DESIGN.md)';
    EXEC dbo.sp_add_jobstep @job_name=@n,@step_name=N'Run',@subsystem=N'TSQL',@database_name=@Db,@command=@c,
                            @on_success_action=1,@on_fail_action=2;
    EXEC dbo.sp_add_jobschedule @job_name=@n,@name=@sched,@enabled=1,
                                @freq_type=8,@freq_interval=1,@freq_recurrence_factor=1,   /* hằng tuần, Chủ nhật */
                                @freq_subday_type=1,@freq_subday_interval=0,@active_start_time=@t;
    EXEC dbo.sp_add_jobserver @job_name=@n,@server_name=N'(local)';
    FETCH NEXT FROM cur INTO @n,@c,@t;
END;
CLOSE cur; DEALLOCATE cur;

SELECT j.name AS JobName,j.enabled,s.name AS ScheduleName,s.freq_type,s.freq_interval,s.active_start_time
FROM dbo.sysjobs j
JOIN dbo.sysjobschedules js ON js.job_id=j.job_id
JOIN dbo.sysschedules s ON s.schedule_id=js.schedule_id
WHERE j.name IN(SELECT JobName FROM @Jobs)
ORDER BY j.name;
GO
