/*
  HU / Component Receipt development-data cleanup precheck.
  SQL Server 2016 compatible. READ ONLY: no DELETE/UPDATE/DDL, no flag changes.
  Purpose: identify only the 16 LEGACY_UNCLASSIFIED HU and receipt rows failing
  migration-300 gate 60091, then expose direct FK dependants before a cleanup is authored.
  Run in FVN_PCTP. Do not infer that every referenced inventory row is disposable.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'BLOCK' AS Result,N'Run only in FVN_PCTP.' AS Detail,DB_NAME() AS CurrentDatabase;
    RETURN;
END;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
BEGIN
    SELECT N'BLOCK' AS Result,N'Required 300/303 schema is missing; no candidate set can be trusted.' AS Detail;
    RETURN;
END;

CREATE TABLE #TargetHU(HandlingUnitId bigint NOT NULL PRIMARY KEY);
INSERT #TargetHU(HandlingUnitId)
SELECT h.HandlingUnitId
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
WHERE l.LifecycleState='LEGACY_UNCLASSIFIED';

CREATE TABLE #TargetReceiptLine(ComponentReceiptLineId bigint NOT NULL PRIMARY KEY);
INSERT #TargetReceiptLine(ComponentReceiptLineId)
SELECT r.ComponentReceiptLineId
FROM MES.FVN_ComponentReceiptLine r
WHERE r.InventoryTransactionId IS NOT NULL
  AND
  (
      r.ReceivedHandlingUnitId IS NULL
      OR NOT EXISTS
         (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
          WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId)
      OR NOT EXISTS
         (SELECT 1
          FROM MES.FVN_HandlingUnit h
          JOIN MES.FVN_HandlingUnitContent c
            ON c.HandlingUnitId=h.HandlingUnitId
           AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo
          JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
          WHERE h.HandlingUnitId=r.ReceivedHandlingUnitId
            AND h.SiteCode=r.SiteCode
            AND c.PackedQty=r.ReceivedQty
            AND l.LifecycleState='IN_STOCK')
  );

SELECT N'SUMMARY' AS Section,
       (SELECT COUNT(*) FROM #TargetHU) AS LegacyUnclassifiedHU,
       (SELECT COUNT(*) FROM #TargetReceiptLine) AS ReceiptLinesFailing60091,
       (SELECT COUNT(*) FROM MES.FVN_ComponentReceiptLine WHERE InventoryTransactionId IS NOT NULL) AS PostedReceiptLines,
       (SELECT COUNT(*) FROM MES.FVN_ComponentReceiptLine WHERE InventoryTransactionId IS NOT NULL AND ReceivedHandlingUnitId IS NOT NULL) AS PostedReceiptLinesWithHU,
       (SELECT COUNT(*) FROM MES.FVN_ComponentReceiptHandlingUnitAllocation) AS ReceiptHUAllocationRows;

SELECT N'TARGET_HU' AS Section,h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
       h.HandlingUnitStatus,l.LifecycleState,l.UpdatedAtUtc,
       (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=h.HandlingUnitId) AS ContentRows,
       (SELECT COUNT(*) FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=h.HandlingUnitId) AS MaterialEventRows,
       (SELECT COUNT(*) FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId) AS LabelPrintRows
FROM #TargetHU t
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=t.HandlingUnitId
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
ORDER BY h.SiteCode,h.HandlingUnitId;

SELECT N'TARGET_RECEIPT_LINE' AS Section,r.ComponentReceiptLineId,r.SiteCode,r.ComponentLotId,
       r.PartNo,r.MaterialLotId,r.ReceivedQty,r.InventoryTransactionId,
       r.ReceivedHandlingUnitId,r.ReceivedLabelPrintId,
       CASE WHEN r.ReceivedHandlingUnitId IS NULL THEN N'MISSING_HU'
            WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId) THEN N'MISSING_ALLOCATION_AUDIT'
            ELSE N'HU_MAPPING_INVALID' END AS FailureReason,
       cl.QrPayload AS ComponentLotQrPayload
FROM #TargetReceiptLine t
JOIN MES.FVN_ComponentReceiptLine r ON r.ComponentReceiptLineId=t.ComponentReceiptLineId
LEFT JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=r.ComponentLotId
ORDER BY r.SiteCode,r.ComponentReceiptLineId;

/* Candidate HU-to-receipt relation: useful for identifying the test-data cluster. */
SELECT N'HU_RECEIPT_LINK' AS Section,
       h.HandlingUnitId,h.QrPayload,r.ComponentReceiptLineId,r.ComponentLotId,
       r.InventoryTransactionId,r.ReceivedHandlingUnitId,
       CASE WHEN r.ReceivedHandlingUnitId=h.HandlingUnitId THEN N'RECEIVED_HU'
            WHEN cl.QrPayload=h.QrPayload THEN N'COMPONENT_QR_MATCH'
            ELSE N'OTHER' END AS LinkKind
FROM #TargetHU t
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=t.HandlingUnitId
LEFT JOIN MES.FVN_ComponentLot cl ON cl.QrPayload=h.QrPayload
LEFT JOIN MES.FVN_ComponentReceiptLine r
  ON r.ComponentLotId=cl.ComponentLotId OR r.ReceivedHandlingUnitId=h.HandlingUnitId
ORDER BY h.HandlingUnitId,r.ComponentReceiptLineId;

/* Direct FK references to the exact candidate HU and receipt-line keys.
   Composite FKs are reported separately and must be reviewed manually. */
DECLARE @sql nvarchar(max)=N'';
;WITH Targets AS
(
    SELECT N'MES.FVN_HandlingUnit' AS ParentName,N'HandlingUnitId' AS ParentColumn,N'#TargetHU' AS TempName,N'HandlingUnitId' AS TempColumn
    UNION ALL
    SELECT N'MES.FVN_ComponentReceiptLine',N'ComponentReceiptLineId',N'#TargetReceiptLine',N'ComponentReceiptLineId'
),
Refs AS
(
    SELECT t.ParentName,t.ParentColumn,t.TempName,t.TempColumn,
           QUOTENAME(OBJECT_SCHEMA_NAME(fk.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(fk.parent_object_id)) AS ChildName,
           pc.name AS ChildColumn,fk.name AS ForeignKeyName,
           (SELECT COUNT(*) FROM sys.foreign_key_columns fkc WHERE fkc.constraint_object_id=fk.object_id) AS ColumnCount
    FROM Targets t
    JOIN sys.foreign_keys fk ON fk.referenced_object_id=OBJECT_ID(t.ParentName)
    JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id=fk.object_id
    JOIN sys.columns pc ON pc.object_id=fk.parent_object_id AND pc.column_id=fkc.parent_column_id
    JOIN sys.columns rc ON rc.object_id=fk.referenced_object_id AND rc.column_id=fkc.referenced_column_id
    WHERE rc.name=t.ParentColumn
)
SELECT @sql=@sql+
    CASE WHEN ColumnCount=1 THEN
      N'SELECT N''FK_DEPENDANT'' AS Section,N'''+REPLACE(ParentName,'''','''''')+N''' AS ParentTable,'+
      N'N'''+REPLACE(ChildName,'''','''''')+N''' AS ChildTable,N'''+REPLACE(ForeignKeyName,'''','''''')+
      N''' AS ForeignKeyName,COUNT_BIG(*) AS ReferencingRows FROM '+ChildName+
      N' c JOIN '+TempName+N' t ON c.'+QUOTENAME(ChildColumn)+N'=t.'+QUOTENAME(TempColumn)+N' HAVING COUNT_BIG(*)>0 UNION ALL '
    ELSE
      N'SELECT N''COMPOSITE_FK_REVIEW'' AS Section,N'''+REPLACE(ParentName,'''','''''')+
      N''' AS ParentTable,N'''+REPLACE(ChildName,'''','''''')+N''' AS ChildTable,N'''+
      REPLACE(ForeignKeyName,'''','''''')+N''' AS ForeignKeyName,CONVERT(bigint,'+CONVERT(nvarchar(10),ColumnCount)+
      N') AS ReferencingRows UNION ALL '
    END
FROM Refs;
IF LEN(@sql)>0
BEGIN
    SET @sql=LEFT(@sql,LEN(@sql)-10);
    EXEC sys.sp_executesql @sql;
END
ELSE
    SELECT N'FK_DEPENDANT' AS Section,N'No direct FK references found for candidate parent keys.' AS Detail;

/* Business-ledger references not necessarily enforced by FK: expose known transaction IDs. */
SELECT N'INVENTORY_TXN_FOR_TARGET_RECEIPTS' AS Section,
       r.ComponentReceiptLineId,r.InventoryTransactionId,it.SiteCode,it.PartNo,it.MaterialLotId,
       it.TransactionType,it.Quantity,it.ReferenceType,it.ReferenceId
FROM #TargetReceiptLine t
JOIN MES.FVN_ComponentReceiptLine r ON r.ComponentReceiptLineId=t.ComponentReceiptLineId
LEFT JOIN MES.FVN_InventoryTransaction it ON it.InventoryTransactionId=r.InventoryTransactionId
ORDER BY r.ComponentReceiptLineId;

SELECT N'POSTURE' AS Section,
       (SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE') AS MultiLotMode,
       (SELECT Status FROM MES.FVN_HandlingUnitPhase1Status WHERE ControlId=1) AS Phase1Status,
       N'PRECHECK_ONLY_NO_DATA_CHANGED' AS Result;
DROP TABLE #TargetHU;
DROP TABLE #TargetReceiptLine;
