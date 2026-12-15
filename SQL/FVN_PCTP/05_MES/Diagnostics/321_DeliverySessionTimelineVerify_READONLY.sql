/*
 Read-only verification for migration 321.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 62192,N'Chỉ chạy trong FVN_PCTP.',1;
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='321';
SELECT
    OBJECT_ID(N'MES.usp_FVN_DeliverySession_Timeline',N'P') AS TimelineProcedureObjectId,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_DeliverySession_Timeline',N'P'))
              LIKE N'%FIFO_ALLOCATED%' THEN 1 ELSE 0 END AS HasAllocationTimeline,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_DeliverySession_Timeline',N'P'))
              LIKE N'%STOCK_ISSUED%' THEN 1 ELSE 0 END AS HasShipmentPostingTimeline;
GO
