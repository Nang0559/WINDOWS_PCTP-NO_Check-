/*
  302_FORWARD_REPAIR_POSTCHECK_READONLY.sql
  Read-only verification after migration 302. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN SELECT N'WRONG_DATABASE' CheckName,DB_NAME() ActualDatabase; RETURN; END;

SELECT N'MIGRATION_302' CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='302')
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'PHASE_CONTROL_UNCHANGED' CheckName,ControlId,PhaseStatus,CutoverAtUtc,CutoverBy
FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;

SELECT N'ONE_LOT_PER_HU_INDEX' CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.indexes
                        WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent')
                          AND name=N'UX_FVN_HandlingUnitContent_OneLotPerHU' AND is_unique=1)
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'RECEIPT_HU_SCHEMA' CheckName,
       CASE WHEN COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NOT NULL
              AND COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NOT NULL
              AND OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
              AND OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
              AND OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NOT NULL
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'DELIVERY_ALLOW_PARTIAL' CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm') AND name=N'@AllowPartial')
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm')) LIKE N'%@AllowPartial=@AllowPartial%'
              AND EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight') AND name=N'@AllowPartial')
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'RECEIPT_HELPER_WIRING' CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit') AND name=N'@ReceiptLineId')
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')) LIKE N'%INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation%'
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post')) LIKE N'%@ReceiptLineId=@ReceiptLineId%'
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'OPERATION_POST_GUARDS' CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post')) LIKE N'%59954%'
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post')) LIKE N'%FVN_HU_OPERATION_POST%'
            THEN N'PASS' ELSE N'FAIL' END Result;

SELECT N'LEGACY_BACKFILL_NOT_CREATED' CheckName,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL
            THEN N'PASS' ELSE N'EXISTING_OR_LEGACY' END Result;

SELECT N'MULTI_CONTENT_HU_REMAINS' CheckName,COUNT_BIG(*) MultiContentHuCount
FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) q;

SELECT N'RECEIPT_LINES_STILL_UNMAPPED' CheckName,
       COUNT_BIG(*) AS CountRows
FROM MES.FVN_ComponentReceiptLine
WHERE InventoryTransactionId IS NOT NULL
  AND (ReceivedHandlingUnitId IS NULL OR NOT EXISTS
       (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        WHERE a.ComponentReceiptLineId=MES.FVN_ComponentReceiptLine.ComponentReceiptLineId));

SELECT N'NO_CUTOVER' CheckName,
       CASE WHEN PhaseStatus='PREPARING' AND CutoverAtUtc IS NULL AND CutoverBy IS NULL
            THEN N'PASS' ELSE N'FAIL' END Result
FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
