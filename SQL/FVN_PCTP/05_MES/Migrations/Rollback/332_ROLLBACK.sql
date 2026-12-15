/*
 Rollback migration 332.
 Only removes the warehouse worklist procedure introduced by this migration.
 It does not modify any production-output vouchers, handovers, receipts, or inventory ledger rows.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59250,N'Rollback 332 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_WarehouseWorklist;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='332';
GO
