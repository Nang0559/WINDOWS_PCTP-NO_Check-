/* Rollback 230: drops the read-only stage rows proc. Grid / Summary procs were never changed by 230. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61610, 'Rollback 230 may run only in FVN_PCTP.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentFlow_StageRows', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '230';
GO
