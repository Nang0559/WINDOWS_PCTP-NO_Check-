/* Rollback 272: gỡ bảng/procedure chính sách nguồn. Procedure import vẫn tham chiếu bảng này nên phải khôi phục
   procedure import từ 262 TRƯỚC (chạy lại phần ALTER PROCEDURE của 262). */
IF EXISTS(SELECT 1 FROM sys.sql_modules m WHERE m.object_id=OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import')
          AND m.definition LIKE N'%FVN_CustomerOrderPartSourcePolicy%')
    THROW 62290,N'Khôi phục procedure import từ migration 262 trước khi rollback 272.',1;
DROP PROCEDURE IF EXISTS MES.usp_FVN_CustomerOrderPartSourcePolicy_List;
DROP PROCEDURE IF EXISTS MES.usp_FVN_CustomerOrderPartSourcePolicy_Save;
DROP TABLE IF EXISTS MES.FVN_CustomerOrderPartSourcePolicy;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='272';
