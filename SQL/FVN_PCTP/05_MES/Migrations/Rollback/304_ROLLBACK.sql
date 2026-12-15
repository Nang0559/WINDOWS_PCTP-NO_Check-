/* Rollback 304: khôi phục thân usp_FVN_FgCombine_Targets của 291 bằng cách chạy lại phần ALTER PROCEDURE MES.usp_FVN_FgCombine_Targets
   trong 291_MES_FgCombinePlanAndPartialPrint.sql, rồi chạy dòng dưới. */
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='304';
