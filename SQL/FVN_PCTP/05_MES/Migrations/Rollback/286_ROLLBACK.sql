/* Rollback 286: khôi phục thân usp_FVN_History_Search của 285 bằng cách chạy lại phần ALTER PROCEDURE trong 285_MES_UnifiedHistorySearch.sql
   (làm TRƯỚC khi chạy file này nếu ứng dụng đang dùng cột mới). */
DROP PROCEDURE IF EXISTS MES.usp_FVN_History_LotTrace;
DROP INDEX IF EXISTS IX_FVN_MaterialExecEvent_Time ON MES.FVN_MaterialExecutionEvent;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='286';
