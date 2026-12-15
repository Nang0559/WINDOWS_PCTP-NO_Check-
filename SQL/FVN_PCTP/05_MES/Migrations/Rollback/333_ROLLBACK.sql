/*
 Rollback migration 333.
 Removes only the pallet-carton lookup procedure introduced by migration 333.
 Does not reverse posted receipts, stock movements, or HU lifecycle events.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59350,N'Rollback 333 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='333';
GO
