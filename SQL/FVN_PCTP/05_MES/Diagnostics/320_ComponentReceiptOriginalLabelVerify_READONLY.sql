/*
 Read-only verification for migration 320. No data changes.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 62092,N'Chỉ chạy trong FVN_PCTP.',1;

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='320';

SELECT
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P'))
                   LIKE N'%M320-CR-PRINT-%' THEN 1 ELSE 0 END AS ReceiptHelperRequestsOriginalLabelForAllSplits,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR'))
                   LIKE N'%p.LabelPrintId IS NULL%' THEN 1 ELSE 0 END AS ReceiptTriggerRequiresLabelRequest;

SELECT
    a.SplitMode,
    COUNT(*) AS ReceiptHuAllocations,
    SUM(CASE WHEN a.LabelPrintId IS NOT NULL THEN 1 ELSE 0 END) AS WithOriginalLabelRequest,
    SUM(CASE WHEN a.LabelPrintId IS NULL THEN 1 ELSE 0 END) AS MissingLabelRequest
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
GROUP BY a.SplitMode
ORDER BY a.SplitMode;
GO
