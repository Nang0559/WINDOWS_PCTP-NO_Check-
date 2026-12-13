/* Read-only postcheck for migration 300. No writes. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;

SELECT N'300_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'API_PARAMETERS' AS CheckName,N'usp_FVN_HandlingUnit_Transition.@ReturnResult' AS ParameterName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition') AND name=N'@ReturnResult') THEN N'OK' ELSE N'MISSING' END AS Result
UNION ALL
SELECT N'API_PARAMETERS',N'usp_FVN_ComponentReceipt_Post.@LabelTemplateCode',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post') AND name=N'@LabelTemplateCode') THEN N'OK' ELSE N'MISSING' END
UNION ALL
SELECT N'API_PARAMETERS',N'usp_FVN_ComponentReceipt_Post.@LabelTemplateVersion',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post') AND name=N'@LabelTemplateVersion') THEN N'OK' ELSE N'MISSING' END
UNION ALL
SELECT N'API_PARAMETERS',N'usp_FVN_ComponentLot_SyncTemHandlingUnit.@ReceiptLineId',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit') AND name=N'@ReceiptLineId') THEN N'OK' ELSE N'MISSING' END;

SELECT N'DELIVERY_CONFIRM_ALLOW_PARTIAL_WIRING' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%@AllowPartial=@AllowPartial%'
            THEN N'OK' ELSE N'FAIL - @AllowPartial is not forwarded to preflight' END AS Result;

SELECT N'RECEIPT_HELPER_CALLER_WIRING' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P')) LIKE N'%@ReceiptLineId=@ReceiptLineId%'
            THEN N'OK' ELSE N'FAIL - receipt line identity is not forwarded to HU helper' END AS Result;

SELECT N'RECEIPT_HELPER_CALLERS' AS CheckName,
       OBJECT_SCHEMA_NAME(m.object_id)+N'.'+OBJECT_NAME(m.object_id) AS CallerName,
       CASE WHEN m.definition LIKE N'%@ReceiptLineId%' THEN N'RECEIPT_LINE_ARGUMENT_PRESENT'
            ELSE N'MISSING_RECEIPT_LINE_ARGUMENT' END AS ContractStatus
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id=m.object_id
WHERE m.definition LIKE N'%usp_FVN_ComponentLot_SyncTemHandlingUnit%'
  AND m.object_id<>OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')
ORDER BY CallerName;

SELECT N'OBJECTS' AS CheckName,v.ObjectName,v.ObjectType,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN N'MISSING' ELSE N'OK' END AS Result
FROM (VALUES
 (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P'),
 (N'MES.usp_FVN_ComponentReceipt_Post',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Create',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P'),
 (N'MES.usp_FVN_Delivery_Confirm',N'P'),
 (N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P'),
 (N'MES.tr_FVN_HUOperation_CommandGuard',N'TR'),
 (N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR'),
 (N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR'),
 (N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U'),
 (N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR'),
 (N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR'),
 (N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR'),
 (N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V'),
 (N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V')
) v(ObjectName,ObjectType);

SELECT N'HU_WITH_MULTIPLE_CONTENT_ROWS' AS CheckName,HandlingUnitId,COUNT_BIG(*) AS ContentRows
FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT_BIG(*)>1;
SELECT N'HU_WITHOUT_LIFECYCLE' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);
SELECT N'LIFECYCLE_STATE_COUNT' AS CheckName,LifecycleState,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnitLifecycle GROUP BY LifecycleState;

SELECT N'GENERATED_HU_LATEST_PRINT_NOT_PRINTED' AS CheckName,h.HandlingUnitId,h.QrPayload,
       l.LifecycleState,latest.PrintStatus AS LatestPrintStatus
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
OUTER APPLY
(
    SELECT TOP(1) p.PrintStatus
    FROM MES.FVN_HandlingUnitLabelPrint p
    WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId
    ORDER BY p.LabelPrintId DESC
) latest
WHERE h.QrPayload LIKE N'FVN-HU:%'
  AND l.LifecycleState IN('CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','HOLD')
  AND ISNULL(latest.PrintStatus,'')<>'PRINTED';

SELECT N'OPERATION_POST_LABEL_GATE' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%59954%'
            THEN N'OK' ELSE N'MISSING' END AS Result;

SELECT N'DELIVERY_CONFIRM_COMMAND_FLAG' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%FVN_HU_DELIVERY_CONFIRM%'
            THEN N'OK' ELSE N'MISSING' END AS Result;

SELECT N'POSTED_DELIVERY_PARTIAL_HU' AS CheckName,s.DeliveryScanId,s.HandlingUnitId,s.ScanQty,c.PackedQty,
       ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
               WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0) AS PostedAllocatedQty,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation a
        WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED') AS PendingAllocationCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation a
        WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED') AS CancelledAllocationCount
FROM MES.FVN_DeliveryScan s
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
WHERE s.HandlingUnitId IS NOT NULL
  AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
             WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
  AND (s.ScanQty<>c.PackedQty
       OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                  WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0)<>c.PackedQty
       OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                 WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED')
       OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                  WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
           AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                      WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED')));

SELECT N'POSTED_DELIVERY_WITHOUT_TRANSACTION' AS CheckName,COUNT_BIG(*) AS AllocationCount
FROM MES.FVN_DeliveryAllocation
WHERE AllocationStatus='POSTED' AND InventoryTransactionId IS NULL;

SELECT N'POSTED_FG_RECEIPT_WITHOUT_TRANSACTION' AS CheckName,COUNT_BIG(*) AS ReceiptCount
FROM MES.FVN_ProductionOutputReceipt
WHERE ReceiptStatus='POSTED' AND InventoryTransactionId IS NULL;

SELECT N'PENDING_DELIVERY_HU_ALLOCATION' AS CheckName,COUNT_BIG(*) AS AllocationCount
FROM MES.FVN_DeliveryAllocation a
JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
WHERE s.HandlingUnitId IS NOT NULL AND a.AllocationStatus='ALLOCATED';

SELECT N'POSTED_DELIVERY_NOT_SHIPPED' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_DeliveryAllocation a
JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=s.HandlingUnitId
WHERE a.AllocationStatus='POSTED' AND s.HandlingUnitId IS NOT NULL
  AND ISNULL(l.LifecycleState,'')<>'SHIPPED';

SELECT N'COMPONENT_RECEIPT_WITHOUT_HU' AS CheckName,COUNT_BIG(*) AS ReceiptLineCount
FROM MES.FVN_ComponentReceiptLine r
WHERE r.InventoryTransactionId IS NOT NULL
  AND
  (
      r.ReceivedHandlingUnitId IS NULL
      OR NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                    WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId)
      OR NOT EXISTS
      (
          SELECT 1
          FROM MES.FVN_HandlingUnit h
          JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
               AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo
          JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
          WHERE h.HandlingUnitId=r.ReceivedHandlingUnitId AND h.SiteCode=r.SiteCode
            AND c.PackedQty=r.ReceivedQty AND l.LifecycleState='IN_STOCK'
      )
  );

SELECT N'COMPONENT_RECEIPT_HU_ALLOCATION' AS CheckName,a.ComponentReceiptLineId,a.ComponentLotId,
       a.SourceHandlingUnitId,a.ReceivedHandlingUnitId,a.LabelPrintId,a.ReceivedQty,
       a.RemainingBeforeQty,a.RemainingAfterQty,a.SplitMode
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
ORDER BY a.ComponentReceiptLineId;

SELECT N'COMPONENT_LOT_PENDING_SOURCE_HU_MISMATCH' AS CheckName,cl.ComponentLotId,cl.SiteCode,cl.QrPayload,
       cl.IssuedQty,cl.ReceivedQty,ISNULL(c.PackedQty,0) AS SourceHuQty,ISNULL(l.LifecycleState,'MISSING') AS SourceHuState
FROM MES.FVN_ComponentLot cl
LEFT JOIN MES.FVN_HandlingUnit h ON h.SiteCode=cl.SiteCode AND h.QrPayload=cl.QrPayload
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId AND c.MaterialLotId=cl.MaterialLotId AND c.PartNo=cl.PartNo
WHERE cl.ReceivedQty>0 AND cl.ReceivedQty<cl.IssuedQty
  AND (h.HandlingUnitId IS NULL OR ISNULL(l.LifecycleState,'MISSING')<>'AWAITING_RECEIPT'
       OR ISNULL(c.PackedQty,-1)<>cl.IssuedQty-cl.ReceivedQty);

SELECT N'COMPONENT_RECEIPT_PARTIAL_PRINT_UNRESOLVED' AS CheckName,a.ComponentReceiptLineId,a.ReceivedHandlingUnitId,
       a.LabelPrintId,latest.PrintStatus AS LatestSuccessfulPrintStatus
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
OUTER APPLY
(
    SELECT TOP(1) p.PrintStatus
    FROM MES.FVN_HandlingUnitLabelPrint p
    WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=a.ReceivedHandlingUnitId
    ORDER BY p.LabelPrintId DESC
) latest
WHERE a.SplitMode='PARTIAL' AND ISNULL(latest.PrintStatus,'')<>'PRINTED';
SELECT N'FG_POSTED_RECEIPT_QTY_MISMATCH' AS CheckName,r.ReceiptId,r.CartonId,r.Qty,c.PackedQty
FROM MES.FVN_ProductionOutputReceipt r
JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
WHERE r.ReceiptStatus='POSTED' AND r.Qty<>c.PackedQty;

SELECT N'RECONCILIATION' AS CheckName,SiteCode,PartNo,MaterialLotId,ActiveHandlingUnitCount,
       HandlingUnitQty,CanonicalOnHandQty,VarianceQty,UnclassifiedHandlingUnitCount
FROM MES.vw_FVN_HandlingUnitInventoryReconciliation
WHERE VarianceQty<>0 OR UnclassifiedHandlingUnitCount>0
ORDER BY SiteCode,PartNo,MaterialLotId;

SELECT N'LEGACY_EVIDENCE' AS CheckName,HandlingUnitId,SiteCode,ContainerCode,HandlingUnitStatus,
       ContentQty,SuggestedState,EvidenceSource,Confidence
FROM MES.vw_FVN_HandlingUnitLegacyEvidence ORDER BY HandlingUnitId;

SELECT N'COMPONENT_LOT_PARTIAL_RECEIPT' AS CheckName,cl.ComponentLotId,cl.SiteCode,cl.QrPayload,
       cl.IssuedQty,cl.ReceivedQty,cl.IssuedQty-cl.ReceivedQty AS RemainingQty,
       h.HandlingUnitId,l.LifecycleState,c.PackedQty AS SourceHuQty
FROM MES.FVN_ComponentLot cl
LEFT JOIN MES.FVN_HandlingUnit h ON h.SiteCode=cl.SiteCode AND h.QrPayload=cl.QrPayload
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
     AND c.MaterialLotId=cl.MaterialLotId AND c.PartNo=cl.PartNo
WHERE cl.ReceivedQty>0 AND cl.ReceivedQty<cl.IssuedQty
ORDER BY cl.SiteCode,cl.ComponentLotId;
SELECT N'COMPONENT_LOT_MULTIPLE_RECEIPT_LINES' AS CheckName,COUNT_BIG(*) AS LotCount
FROM (SELECT ComponentLotId FROM MES.FVN_ComponentReceiptLine GROUP BY ComponentLotId HAVING COUNT_BIG(*)>1) q;
SELECT N'PHASE1_READINESS' AS CheckName,* FROM MES.vw_FVN_HandlingUnitPhase1Readiness;
SELECT N'LEGACY_TRANSFORM_MODE' AS CheckName,FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc
FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='LEGACY_HU_TRANSFORM_MODE';
GO

SELECT N'DELIVERY_CONFIRM_ALLOW_PARTIAL_PARAMETER' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters
                        WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm')
                          AND name=N'@AllowPartial')
            THEN N'OK' ELSE N'FAIL' END AS Result;
SELECT N'LEGACY_TEM_BACKFILL_API' AS CheckName,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NOT NULL
            THEN N'OK' ELSE N'FAIL' END AS Result;
GO
