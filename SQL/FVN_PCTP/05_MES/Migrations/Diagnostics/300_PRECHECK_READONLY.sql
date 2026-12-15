/* Read-only precheck for migration 300. No writes. Run after 297, 298 and 299. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;

SELECT N'297_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'298_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'299_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'OPERATION_POST_LABEL_GATE' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%59954%'
            THEN N'OK' ELSE N'MISSING - refresh migration 299 before 300' END AS Result;
SELECT N'DELIVERY_CONFIRM_API' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NOT NULL THEN N'OK' ELSE N'MISSING - migration 141 is required' END AS Result;
SELECT N'POST_API_COMMAND_FLAG' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%FVN_HU_OPERATION_POST%'
            THEN N'OK' ELSE N'MISSING - refresh migration 299 before 300' END AS Result;

SELECT N'DELIVERY_CONFIRM_ALLOW_PARTIAL_WIRING' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%@AllowPartial=@AllowPartial%'
            THEN N'OK' ELSE N'FAIL - @AllowPartial is not forwarded to preflight' END AS Result;

SELECT N'ONE_LOT_UNIQUE_CONSTRAINT' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.key_constraints
                        WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent')
                          AND name=N'UQ_FVN_HandlingUnitContent_OneLot')
            THEN N'PRESENT' ELSE N'MISSING' END AS Result;
SELECT N'HU_WITH_MULTIPLE_CONTENT_ROWS' AS CheckName,HandlingUnitId,COUNT_BIG(*) AS ContentRows
FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT_BIG(*)>1;

SELECT N'LIFECYCLE_STATE_COUNT' AS CheckName,LifecycleState,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnitLifecycle GROUP BY LifecycleState;
SELECT N'HU_WITHOUT_LIFECYCLE' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);

SELECT N'COMPONENT_RECEIPT_WITHOUT_HU' AS CheckName,COUNT_BIG(*) AS ReceiptLineCount
FROM MES.FVN_ComponentReceiptLine r
WHERE r.InventoryTransactionId IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h WHERE h.SiteCode=r.SiteCode AND h.QrPayload=r.QrPayload);

SELECT N'COMPONENT_LOT_PARTIAL_RECEIPT' AS CheckName,ComponentLotId,SiteCode,PartNo,IssuedQty,ReceivedQty,Status
FROM MES.FVN_ComponentLot WHERE ReceivedQty>0 AND ReceivedQty<IssuedQty;

SELECT N'COMPONENT_LOT_MULTIPLE_RECEIPT_LINES' AS CheckName,ComponentLotId,COUNT_BIG(*) AS ReceiptLineCount
FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1;

SELECT N'FG_RECEIPT_PARTIAL_CARTON' AS CheckName,r.ReceiptId,r.CartonId,r.Qty,c.PackedQty
FROM MES.FVN_ProductionOutputReceipt r
JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
WHERE r.ReceiptStatus='POSTED' AND r.Qty<>c.PackedQty;

SELECT N'LEGACY_OPEN_TRANSFORMS' AS CheckName,N'FVN_HandlingUnitSplitMerge' AS SourceTable,COUNT_BIG(*) AS OpenCount
FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_TRANSFORMS',N'FVN_ComponentLotCombine',COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_TRANSFORMS',N'FVN_FgLotCombine',COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN';

SELECT N'PENDING_LABEL_PRINTS' AS CheckName,COUNT_BIG(*) AS PendingCount
FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED';
SELECT N'PARTIAL_ISSUE_OR_CONSUME_HISTORY' AS CheckName,e.HandlingUnitId,c.PackedQty,
       SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN e.Quantity ELSE 0 END) AS WipIssuedQty,
       SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) AS ConsumedQty
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=e.HandlingUnitId
GROUP BY e.HandlingUnitId,c.PackedQty
HAVING SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP') THEN e.Quantity ELSE 0 END)<>c.PackedQty
    OR SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty);

SELECT N'PARTIAL_NG_RETURN_HISTORY' AS CheckName,e.HandlingUnitId,c.PackedQty,
       SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) AS NgReturnedQty
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=e.HandlingUnitId
GROUP BY e.HandlingUnitId,c.PackedQty
HAVING SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty);

SELECT N'MODULE_READS_HU_CONTENT' AS CheckName,
       OBJECT_SCHEMA_NAME(m.object_id)+N'.'+OBJECT_NAME(m.object_id) AS ModuleName,o.type_desc
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE m.definition LIKE N'%FVN_HandlingUnitContent%'
ORDER BY ModuleName;

SELECT N'300_PARTIAL_OBJECTS' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
              AND OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NULL
            THEN N'NONE' ELSE N'FOUND - inspect before applying' END AS Result;
GO

SELECT N'DELIVERY_CONFIRM_ALLOW_PARTIAL_PARAMETER' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters
                        WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm')
                          AND name=N'@AllowPartial')
            THEN N'PRESENT' ELSE N'MISSING' END AS Result;
SELECT N'LEGACY_TEM_BACKFILL_API' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NOT NULL
            THEN N'PRESENT' ELSE N'MISSING' END AS Result;
GO
