/* Rollback 231: removes the 231 marker. Re-run 230 (drop + create of usp_FVN_ComponentFlow_StageRows) to restore the 230 body. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61630, 'Rollback 231 may run only in FVN_PCTP.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentFlow_StageRows', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '231';
GO
PRINT N'Procedure dropped. Re-run 230 body (CREATE PROCEDURE MES.usp_FVN_ComponentFlow_StageRows) if 230 stays applied.';
GO
