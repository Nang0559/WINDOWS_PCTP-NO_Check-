/* Rollback 282: removes the retention policy, audit table and procedures. Rows that a purge already deleted cannot be restored by this script. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62960,N'Rollback 282 chỉ chạy trong FVN_PCTP.',1;
GO
IF OBJECT_ID(N'IFS.usp_FVN_SyncStage_Purge',N'P') IS NOT NULL DROP PROCEDURE IFS.usp_FVN_SyncStage_Purge;
IF OBJECT_ID(N'IFS.usp_FVN_SyncStageRetention_Approve',N'P') IS NOT NULL DROP PROCEDURE IFS.usp_FVN_SyncStageRetention_Approve;
IF OBJECT_ID(N'IFS.FVN_SyncStagePurgeRun',N'U') IS NOT NULL DROP TABLE IFS.FVN_SyncStagePurgeRun;
IF OBJECT_ID(N'IFS.FVN_SyncStageRetentionPolicy',N'U') IS NOT NULL DROP TABLE IFS.FVN_SyncStageRetentionPolicy;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='282';
GO
