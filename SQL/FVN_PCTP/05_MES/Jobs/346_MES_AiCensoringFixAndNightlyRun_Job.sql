-- Chuyển job đêm sang MES.usp_FVN_AI_Nightly (00:30). Chạy sau migration 346. SQL Express không có Agent.
USE msdb;
IF EXISTS(SELECT 1 FROM dbo.sysjobs WHERE name=N'PCTP AI Forecast')
    EXEC dbo.sp_update_jobstep @job_name=N'PCTP AI Forecast', @step_id=1,
         @database_name=N'FVN_PCTP', @command=N'EXEC MES.usp_FVN_AI_Nightly;';
ELSE
BEGIN
    EXEC dbo.sp_add_job @job_name=N'PCTP AI Forecast';
    EXEC dbo.sp_add_jobstep @job_name=N'PCTP AI Forecast', @step_name=N'Nightly',
         @database_name=N'FVN_PCTP', @command=N'EXEC MES.usp_FVN_AI_Nightly;';
    EXEC dbo.sp_add_jobschedule @job_name=N'PCTP AI Forecast', @name=N'Daily 0030',
         @freq_type=4, @freq_interval=1, @active_start_time=003000;
    EXEC dbo.sp_add_jobserver @job_name=N'PCTP AI Forecast';
END
