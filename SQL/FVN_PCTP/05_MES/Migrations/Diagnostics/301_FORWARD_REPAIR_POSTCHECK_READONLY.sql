/*
  Read-only POSTCHECK for migration 301.
  Run after 301_MES_HandlingUnitPhase1ForwardRepair.sql.
  No DDL, DML, session context, or transaction changes.
*/
SET NOCOUNT ON;

SELECT N'MIGRATION_301' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='301')
            THEN N'APPLIED' ELSE N'MISSING' END AS Result;

SELECT N'PHASE1_CONTROL' AS CheckName,ControlId,PhaseStatus,CutoverAtUtc,CutoverBy,UpdatedAtUtc
FROM MES.FVN_HandlingUnitPhase1Control
WHERE ControlId=1;

SELECT N'RECEIPT_LINE_COLUMN' AS CheckName,c.name AS ColumnName,t.name AS DataType,c.max_length,c.is_nullable
FROM sys.columns c
JOIN sys.types t ON t.user_type_id=c.user_type_id
WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
  AND c.name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId')
ORDER BY c.column_id;

SELECT N'RECEIPT_ALLOCATION_OBJECT' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL THEN N'MISSING' ELSE N'PRESENT' END AS Result;

IF OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
BEGIN
    SELECT N'RECEIPT_ALLOCATION_COLUMN' AS CheckName,c.name AS ColumnName,t.name AS DataType,c.max_length,c.is_nullable
    FROM sys.columns c JOIN sys.types t ON t.user_type_id=c.user_type_id
    WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation')
    ORDER BY c.column_id;

    EXEC sys.sp_executesql N'
        SELECT N''RECEIPT_ALLOCATION_ROW_COUNT'' AS CheckName,COUNT_BIG(*) AS AllocationRows
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation;';
END;

SELECT N'RECEIPT_GUARD' AS CheckName,
       N'MES.tr_FVN_ComponentReceiptLine_HULifecycle' AS ObjectName,
       CASE WHEN OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL THEN N'MISSING' ELSE N'PRESENT' END AS Result
UNION ALL
SELECT N'RECEIPT_GUARD',N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',
       CASE WHEN OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL THEN N'MISSING' ELSE N'PRESENT' END;

SELECT N'DELIVERY_CONFIRM_CONTRACT' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm') AND name=N'@AllowPartial')
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm')) LIKE N'%@AllowPartial=@AllowPartial%'
              AND EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight') AND name=N'@AllowPartial')
            THEN N'OK' ELSE N'FAIL' END AS Result;

SELECT N'COMPONENT_RECEIPT_HELPER_CONTRACT' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit') AND name=N'@ReceiptLineId')
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')) LIKE N'%INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation%'
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post')) LIKE N'%@ReceiptLineId=@ReceiptLineId%'
            THEN N'OK' ELSE N'FAIL' END AS Result;

SELECT N'LEGACY_BACKFILL_API' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL THEN N'MISSING' ELSE N'PRESENT' END AS Result;

SELECT N'OPERATION_POST_CONTRACT' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%59954%'
              AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%FVN_HU_OPERATION_POST%'
            THEN N'OK' ELSE N'FAIL' END AS Result;

SELECT N'LEGACY_UNCLASSIFIED_COUNT' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED';

IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NOT NULL
    EXEC sys.sp_executesql N'
        SELECT N''RECEIPT_LINES_WITHOUT_HU'' AS CheckName,COUNT_BIG(*) AS ReceiptLineCount
        FROM MES.FVN_ComponentReceiptLine
        WHERE InventoryTransactionId IS NOT NULL AND ReceivedHandlingUnitId IS NULL;';
ELSE
    SELECT N'RECEIPT_LINES_WITHOUT_HU' AS CheckName,N'NOT_QUERYABLE' AS Result;

SELECT N'ONE_LOT_PER_HU_VIOLATION' AS CheckName,COUNT_BIG(*) AS HuCount
FROM
(
    SELECT HandlingUnitId
    FROM MES.FVN_HandlingUnitContent
    GROUP BY HandlingUnitId
    HAVING COUNT(DISTINCT MaterialLotId)>1 OR COUNT(DISTINCT PartNo)>1
) x;

IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
    EXEC sys.sp_executesql N'
        SELECT N''RECEIPT_ALLOCATION_MISMATCH'' AS CheckName,COUNT_BIG(*) AS MismatchCount
        FROM MES.FVN_ComponentReceiptLine r
        LEFT JOIN MES.FVN_ComponentReceiptHandlingUnitAllocation a
          ON a.ComponentReceiptLineId=r.ComponentReceiptLineId
        WHERE r.ReceivedHandlingUnitId IS NOT NULL
          AND (a.ComponentReceiptLineId IS NULL OR a.ReceivedHandlingUnitId<>r.ReceivedHandlingUnitId
               OR ISNULL(a.LabelPrintId,0)<>ISNULL(r.ReceivedLabelPrintId,0));';
ELSE
    SELECT N'RECEIPT_ALLOCATION_MISMATCH' AS CheckName,N'NOT_QUERYABLE' AS Result;
GO
