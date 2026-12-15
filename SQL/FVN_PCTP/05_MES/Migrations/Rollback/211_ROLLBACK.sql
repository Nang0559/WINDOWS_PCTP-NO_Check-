/* Rollback of migration 211: drops the V2 import procedure / table type. The column MES.FVN_ComponentPurchaseOrderLine.OrderDate is kept (data). Run in FVN_PCTP. NOT EXECUTED. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 59725,N'Rollback 211 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='211') THROW 59726,N'Migration 211 chưa được áp dụng.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentPO_ImportV2;
GO
IF TYPE_ID(N'MES.FVN_ComponentPoImportLineV2') IS NOT NULL DROP TYPE MES.FVN_ComponentPoImportLineV2;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='211';
GO
