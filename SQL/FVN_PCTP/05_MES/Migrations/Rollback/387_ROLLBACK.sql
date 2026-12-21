/* Rollback 387: gỡ MES.usp_FVN_ComponentPO_LabelList và bản ghi migration 387. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67190,N'Rollback 387 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='387')
    THROW 67191,N'Migration 387 chưa được ghi nhận.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelList',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ComponentPO_LabelList;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='387';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
