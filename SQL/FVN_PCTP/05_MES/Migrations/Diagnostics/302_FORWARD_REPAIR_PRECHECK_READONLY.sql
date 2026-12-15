/*
  302_FORWARD_REPAIR_PRECHECK_READONLY.sql
  Read-only inspection for the partial 300 state. SQL Server 2016 compatible.
  Does not alter data, schema, session context or migration ledger.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN SELECT N'WRONG_DATABASE' CheckName,DB_NAME() ActualDatabase; RETURN; END;

SELECT N'LEDGER' CheckName,MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('297','298','299','300','301','302')
ORDER BY MigrationVersion;

SELECT N'PHASE_CONTROL' CheckName,ControlId,PhaseStatus,CutoverAtUtc,CutoverBy
FROM MES.FVN_HandlingUnitPhase1Control;

SELECT N'MULTI_CONTENT_HU' CheckName,h.HandlingUnitId,h.SiteCode,h.QrPayload,
       COUNT(*) ContentRows,COUNT(DISTINCT c.MaterialLotId) LotCount,
       COUNT(DISTINCT c.PartNo) PartCount,SUM(c.PackedQty) TotalQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
GROUP BY h.HandlingUnitId,h.SiteCode,h.QrPayload
HAVING COUNT(*)>1 OR COUNT(DISTINCT c.MaterialLotId)>1 OR COUNT(DISTINCT c.PartNo)>1
ORDER BY h.SiteCode,h.HandlingUnitId;

SELECT N'RECEIPT_MAPPING_GAPS' CheckName,r.ComponentReceiptLineId,r.ComponentLotId,
       r.SiteCode,r.PartNo,r.MaterialLotId,r.ReceivedQty,r.InventoryTransactionId,
       CASE WHEN COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL THEN N'NOT_ADDED_YET'
            ELSE N'PRESENT' END AS MappingColumnStatus
FROM MES.FVN_ComponentReceiptLine r
WHERE r.InventoryTransactionId IS NOT NULL
ORDER BY r.ComponentReceiptLineId;

SELECT N'LEGACY_UNCLASSIFIED_HU_DETAIL' CheckName,h.HandlingUnitId,h.SiteCode,h.QrPayload,
       h.HandlingUnitStatus,l.LifecycleState,c.PartNo,c.MaterialLotId,c.PackedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
WHERE l.LifecycleState='LEGACY_UNCLASSIFIED'
ORDER BY h.SiteCode,h.HandlingUnitId;

IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NOT NULL
    SELECT N'HU_LABEL_PRINT_HISTORY' CheckName,p.*
    FROM MES.FVN_HandlingUnitLabelPrint p
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
    JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
    WHERE l.LifecycleState='LEGACY_UNCLASSIFIED'
    ORDER BY p.HandlingUnitId,p.LabelPrintId;

IF OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NOT NULL
    SELECT N'HU_OPERATION_DEPENDENCIES' CheckName,ol.*,o.OperationType,o.OperationStatus
    FROM MES.FVN_HandlingUnitOperationLine ol
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId
    WHERE ol.HandlingUnitId IN
          (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
    ORDER BY ol.HandlingUnitId,ol.OperationId,ol.[LineNo];

IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NOT NULL
    SELECT N'HU_MATERIAL_EVENT_DEPENDENCIES' CheckName,e.*
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId IN
          (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
    ORDER BY e.HandlingUnitId;

IF OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NOT NULL
    SELECT N'HU_DELIVERY_SCAN_DEPENDENCIES' CheckName,s.*
    FROM MES.FVN_DeliveryScan s
    WHERE s.HandlingUnitId IN
          (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
    ORDER BY s.DeliveryScanId;

IF OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NOT NULL
   AND COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'InventoryTransactionId') IS NOT NULL
    SELECT N'RECEIPT_INVENTORY_TRANSACTION_DEPENDENCIES' CheckName,t.*
    FROM MES.FVN_InventoryTransaction t
    JOIN MES.FVN_ComponentReceiptLine r ON r.InventoryTransactionId=t.InventoryTransactionId
    ORDER BY r.ComponentReceiptLineId;

SELECT N'RECEIPT_LINE_COLUMNS' CheckName,c.column_id,c.name,t.name DataType,c.is_nullable
FROM sys.columns c JOIN sys.types t ON t.user_type_id=c.user_type_id
WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
ORDER BY c.column_id;

SELECT N'LIVE_API_PARAMETERS' CheckName,OBJECT_SCHEMA_NAME(p.object_id)+N'.'+OBJECT_NAME(p.object_id) ObjectName,
       p.name ParameterName,TYPE_NAME(p.user_type_id) DataType,p.max_length,p.is_output
FROM sys.parameters p
WHERE p.object_id IN(OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight'),OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm'),
                     OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit'),
                     OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post'))
ORDER BY ObjectName,p.parameter_id;

SELECT N'REQUIRED_OBJECTS' CheckName,v.ObjectName,v.ObjectType,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN N'MISSING' ELSE N'PRESENT' END ObjectState
FROM (VALUES
 (N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U'),
 (N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR'),
 (N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR'),
 (N'MES.tr_FVN_HUOperation_CommandGuard',N'TR'),
 (N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR'),
 (N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V'),
 (N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P')
) v(ObjectName,ObjectType);

IF OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NOT NULL
    SELECT N'ALLOCATION_TABLE_COLUMNS' CheckName,c.column_id,c.name,t.name DataType,c.is_nullable
    FROM sys.columns c
    JOIN sys.types t ON t.user_type_id=c.user_type_id
    WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation')
    ORDER BY c.column_id;

SELECT N'RECEIPT_HU_INDEXES' CheckName,i.name IndexName,i.is_unique,i.has_filter,i.filter_definition
FROM sys.indexes i
WHERE i.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
  AND i.name IN(N'UX_FVN_ComponentReceiptLine_ReceivedHU');

SELECT N'RECEIPT_HU_FOREIGN_KEYS' CheckName,fk.name ForeignKeyName,
       OBJECT_SCHEMA_NAME(fk.parent_object_id)+N'.'+OBJECT_NAME(fk.parent_object_id) ParentObject,
       fk.is_disabled,fk.is_not_trusted
FROM sys.foreign_keys fk
WHERE fk.name IN
(
 N'FK_FVN_ComponentReceiptLine_ReceivedHU',
 N'FK_FVN_ComponentReceiptLine_ReceivedLabelPrint',
 N'FK_FVN_ComponentReceiptHUAllocation_Line',
 N'FK_FVN_ComponentReceiptHUAllocation_SourceHU',
 N'FK_FVN_ComponentReceiptHUAllocation_ReceivedHU',
 N'FK_FVN_ComponentReceiptHUAllocation_Print'
)
ORDER BY fk.name;

SELECT N'FK_DEPENDENCIES_HU_RECEIPT_DELIVERY_INVENTORY' CheckName,
       OBJECT_SCHEMA_NAME(fk.parent_object_id)+N'.'+OBJECT_NAME(fk.parent_object_id) ParentObject,
       fk.name ForeignKeyName,
       OBJECT_SCHEMA_NAME(fk.referenced_object_id)+N'.'+OBJECT_NAME(fk.referenced_object_id) ReferencedObject,
       fk.delete_referential_action_desc DeleteAction
FROM sys.foreign_keys fk
WHERE fk.parent_object_id IN(OBJECT_ID(N'MES.FVN_HandlingUnit'),OBJECT_ID(N'MES.FVN_HandlingUnitContent'),
                             OBJECT_ID(N'MES.FVN_ComponentReceiptLine'),OBJECT_ID(N'MES.FVN_DeliveryScan'),
                             OBJECT_ID(N'MES.FVN_DeliveryAllocation'),OBJECT_ID(N'MES.FVN_InventoryTransaction'))
   OR fk.referenced_object_id IN(OBJECT_ID(N'MES.FVN_HandlingUnit'),OBJECT_ID(N'MES.FVN_HandlingUnitContent'),
                                 OBJECT_ID(N'MES.FVN_ComponentReceiptLine'),OBJECT_ID(N'MES.FVN_DeliveryScan'),
                                 OBJECT_ID(N'MES.FVN_DeliveryAllocation'),OBJECT_ID(N'MES.FVN_InventoryTransaction'))
ORDER BY ParentObject,fk.name;
