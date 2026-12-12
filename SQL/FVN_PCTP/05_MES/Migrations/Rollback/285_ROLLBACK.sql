DROP PROCEDURE IF EXISTS MES.usp_FVN_History_Search;
DROP INDEX IF EXISTS IX_FVN_InvTxn_Site_Time ON MES.FVN_InventoryTransaction;
DROP INDEX IF EXISTS IX_FVN_DeliveryScan_Lot_Time ON MES.FVN_DeliveryScan;
DROP INDEX IF EXISTS IX_FVN_DeliveryScan_QrHash ON MES.FVN_DeliveryScan;
DROP INDEX IF EXISTS IX_FVN_DeliveryScan_Time ON MES.FVN_DeliveryScan;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='285';
