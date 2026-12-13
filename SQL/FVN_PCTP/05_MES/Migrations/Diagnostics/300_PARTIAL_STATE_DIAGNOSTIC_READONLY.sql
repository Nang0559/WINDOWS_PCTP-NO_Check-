/*
 Read-only forensic diagnostic for an interrupted/partially applied migration 300.
 Run only against FVN_PCTP. No DDL, DML, transaction, or session-context changes.
 Do NOT rerun migration 300 until this report has been reviewed.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualDatabase;
    RETURN;
END;

SELECT N'MIGRATION_LEDGER_300' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
            THEN N'PRESENT' ELSE N'ABSENT' END AS Result;

SELECT N'PARTIAL_300_OBJECT' AS CheckName,v.ObjectName,v.ObjectType,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN N'ABSENT' ELSE N'PRESENT' END AS ObjectState,
       o.create_date,o.modify_date
FROM (VALUES
 (N'MES.FVN_HandlingUnitPhase1Control',N'U'),
 (N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U'),
 (N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR'),
 (N'MES.tr_FVN_HUOperation_CommandGuard',N'TR'),
 (N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR'),
 (N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR'),
 (N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR'),
 (N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P'),
 (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P'),
 (N'MES.usp_FVN_ComponentReceipt_Post',N'P'),
 (N'MES.usp_FVN_Delivery_Confirm',N'P'),
 (N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Create',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P'),
 (N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V'),
 (N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V')
) v(ObjectName,ObjectType)
LEFT JOIN sys.objects o ON o.object_id=OBJECT_ID(v.ObjectName,v.ObjectType)
ORDER BY v.ObjectName;

IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NOT NULL
BEGIN
    SELECT N'PHASE1_CONTROL_ROW' AS CheckName,ControlId,PhaseStatus,CutoverAtUtc,CutoverBy,Notes,UpdatedAtUtc
    FROM MES.FVN_HandlingUnitPhase1Control;
END;

IF OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NOT NULL
BEGIN
    SELECT N'RECEIPT_LINE_COLUMNS' AS CheckName,c.name AS ColumnName,t.name AS DataType,c.max_length,c.is_nullable
    FROM sys.columns c
    JOIN sys.types t ON t.user_type_id=c.user_type_id
    WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
      AND c.name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId',N'ComponentReceiptLineId',
                    N'ComponentLotId',N'InventoryTransactionId',N'ReceivedQty',N'QrPayload')
    ORDER BY c.column_id;
END;

SELECT N'DELIVERY_CONFIRM_API' AS CheckName,p.name AS ParameterName,
       TYPE_NAME(p.user_type_id) AS DataType,p.max_length,p.is_output
FROM sys.parameters p
WHERE p.object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm')
ORDER BY p.parameter_id;

SELECT N'DELIVERY_CONFIRM_WIRING' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%@AllowPartial=@AllowPartial%'
            THEN N'OK' ELSE N'MISSING' END AS AllowPartialForwarded,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%FVN_HU_DELIVERY_CONFIRM%'
            THEN N'OK' ELSE N'MISSING' END AS HuCommandFlag;

SELECT N'OPERATION_POST_API' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%59954%'
            THEN N'OK' ELSE N'MISSING' END AS OutputLabelGate,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%FVN_HU_OPERATION_POST%'
            THEN N'OK' ELSE N'MISSING' END AS CommandFlag;

SELECT N'RECEIPT_HELPER_API' AS CheckName,p.name AS ParameterName,
       TYPE_NAME(p.user_type_id) AS DataType,p.max_length,p.is_output
FROM sys.parameters p
WHERE p.object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')
ORDER BY p.parameter_id;

SELECT N'RECEIPT_HELPER_WIRING' AS CheckName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P')) LIKE N'%@ReceiptLineId=@ReceiptLineId%'
            THEN N'OK' ELSE N'MISSING' END AS ReceiptLineIdForwarded,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NOT NULL
            THEN N'PRESENT' ELSE N'MISSING' END AS LegacyBackfillApi;

SELECT N'LEGACY_UNCLASSIFIED_DETAIL' AS CheckName,h.HandlingUnitId,h.SiteCode,h.QrPayload,
       h.HandlingUnitStatus,c.PartNo,c.MaterialLotId,c.PackedQty,l.LifecycleState
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
WHERE l.LifecycleState='LEGACY_UNCLASSIFIED'
ORDER BY h.SiteCode,h.HandlingUnitId;

IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
BEGIN
    /* Dynamic SQL is required: SQL Server binds column names before evaluating IF. */
    EXEC sys.sp_executesql N'
        SELECT N''COMPONENT_RECEIPT_WITHOUT_HU_DETAIL'' AS CheckName,
               r.ComponentReceiptLineId,r.ComponentLotId,r.SiteCode,r.PartNo,r.MaterialLotId,
               r.ReceivedQty,r.InventoryTransactionId,r.ReceivedHandlingUnitId,
               cl.QrPayload,cl.IssuedQty,cl.ReceivedQty AS TemReceivedQty,cl.Status AS TemStatus
        FROM MES.FVN_ComponentReceiptLine r
        LEFT JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=r.ComponentLotId
        WHERE r.InventoryTransactionId IS NOT NULL
          AND (r.ReceivedHandlingUnitId IS NULL
               OR NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                             WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId))
        ORDER BY r.ComponentReceiptLineId;';
END
ELSE
    SELECT N'COMPONENT_RECEIPT_WITHOUT_HU_DETAIL' AS CheckName,
           N'NOT_QUERYABLE' AS Result,
           N'Migration 300 has not added the receipt-HU mapping column/table yet.' AS Detail;
GO
