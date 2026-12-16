/*
 READ-ONLY diagnostic: AI forecast outbound posting coverage.
 Run in FVN_PCTP after migrations 033, 034, 186, 216 and 334.
 This script does not write, repair, reverse or backfill any inventory transaction.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 64200,N'Chỉ chạy trong FVN_PCTP.',1;

PRINT N'1. SQL modules that reference the canonical inventory ledger/posting boundary';
SELECT s.name AS SchemaName,o.name AS ObjectName,o.type_desc AS ObjectType,
       CASE WHEN m.definition LIKE N'%INSERT%FVN_InventoryTransaction%' THEN 1 ELSE 0 END AS HasDirectInsert,
       CASE WHEN m.definition LIKE N'%UPDATE%FVN_InventoryTransaction%' THEN 1 ELSE 0 END AS HasDirectUpdate,
       CASE WHEN m.definition LIKE N'%usp_FVN_PCTP_PostStockMovement%' THEN 1 ELSE 0 END AS CallsCanonicalPosting,
       CASE WHEN m.definition LIKE N'%MovementType%ISSUE%' THEN 1 ELSE 0 END AS MentionsIssue,
       CASE WHEN m.definition LIKE N'%MovementType%MOVE%' THEN 1 ELSE 0 END AS MentionsMove
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id=m.object_id
JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE o.is_ms_shipped=0
  AND (m.definition LIKE N'%FVN_InventoryTransaction%'
       OR m.definition LIKE N'%usp_FVN_PCTP_PostStockMovement%')
ORDER BY s.name,o.type_desc,o.name;

PRINT N'2. Actual posted ledger volume by movement and reference type';
IF OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NOT NULL
BEGIN
    SELECT MovementType,ReferenceType,
           COUNT_BIG(*) AS TransactionCount,
           SUM(Quantity) AS TotalQuantity,
           MIN(TransactionAtUtc) AS FirstTransactionAtUtc,
           MAX(TransactionAtUtc) AS LastTransactionAtUtc,
           SUM(CASE WHEN ReversalOfTransactionId IS NOT NULL THEN 1 ELSE 0 END) AS ReversalRows,
           SUM(CASE WHEN EXISTS
               (SELECT 1 FROM MES.FVN_InventoryTransaction r
                WHERE r.ReversalOfTransactionId=t.InventoryTransactionId) THEN 1 ELSE 0 END) AS ReversedOriginalRows
    FROM MES.FVN_InventoryTransaction t
    GROUP BY MovementType,ReferenceType
    ORDER BY MovementType,ReferenceType;
END;

PRINT N'3. Component issue-to-WIP must be MOVE; it is not consumption';
IF OBJECT_ID(N'MES.FVN_ComponentIssueLine',N'U') IS NOT NULL
 AND OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NOT NULL
BEGIN
    SELECT COUNT_BIG(*) AS IssueLines,
           SUM(CASE WHEN t.InventoryTransactionId IS NULL THEN 1 ELSE 0 END) AS MissingLedgerRows,
           SUM(CASE WHEN t.MovementType<>'MOVE' OR t.ReferenceType<>'COMPONENT_TO_WIP' THEN 1 ELSE 0 END) AS WrongMovementRows,
           SUM(CASE WHEN t.MovementType='MOVE' AND t.ReferenceType='COMPONENT_TO_WIP' THEN 1 ELSE 0 END) AS CorrectTransferRows
    FROM MES.FVN_ComponentIssueLine l
    LEFT JOIN MES.FVN_InventoryTransaction t
      ON t.InventoryTransactionId=l.InventoryTransactionId
     AND t.SiteCode=(SELECT h.SiteCode FROM MES.FVN_ComponentIssue h WHERE h.ComponentIssueId=
                     (SELECT x.ComponentIssueId FROM MES.FVN_ComponentIssueLine x WHERE x.ComponentIssueLineId=l.ComponentIssueLineId));
END;

PRINT N'4. Actual production material consumption must link to ISSUE / PRODUCTION_CONSUME';
IF OBJECT_ID(N'MES.FVN_MaterialExecutionEvent',N'U') IS NOT NULL
 AND OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NOT NULL
BEGIN
    SELECT e.EventType,COUNT_BIG(*) AS EventCount,
           SUM(CASE WHEN t.InventoryTransactionId IS NULL THEN 1 ELSE 0 END) AS MissingLedgerRows,
           SUM(CASE WHEN e.EventType='CONSUME'
                     AND (t.MovementType<>'ISSUE' OR t.ReferenceType<>'PRODUCTION_CONSUME')
                    THEN 1 ELSE 0 END) AS WrongConsumptionPostingRows,
           SUM(CASE WHEN e.EventType='CONSUME'
                     AND t.MovementType='ISSUE' AND t.ReferenceType='PRODUCTION_CONSUME'
                    THEN 1 ELSE 0 END) AS CorrectConsumptionRows
    FROM MES.FVN_MaterialExecutionEvent e
    LEFT JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
    GROUP BY e.EventType;
END;

PRINT N'5. Recent ISSUE detail: use this to identify shipment/consumption references before changing the forecast filter';
SELECT TOP(200) InventoryTransactionId,SiteCode,PartNo,MovementType,Quantity,
       FromStockState,ToStockState,ReferenceType,ReferenceNo,ReferenceLineNo,
       TransactionAtUtc,ReversalOfTransactionId
FROM MES.FVN_InventoryTransaction
WHERE MovementType='ISSUE'
ORDER BY TransactionAtUtc DESC,InventoryTransactionId DESC;
