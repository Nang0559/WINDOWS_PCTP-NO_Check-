/*
  Read-only precheck for migration 303. No DDL/DML, no data changes.
  SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
    THROW 60350,N'Precheck chỉ chạy trong FVN_PCTP.',1;

SELECT N'LEDGER_300' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THEN 'OK' ELSE 'MISSING' END AS Result
UNION ALL SELECT N'LEDGER_303',
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303') THEN 'ALREADY_APPLIED' ELSE 'NOT_APPLIED' END
UNION ALL SELECT N'PHASE1_PREPARING',
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus='PREPARING') THEN 'OK' ELSE 'CHECK' END
UNION ALL SELECT N'RECEIPT_HU_COLUMN',
       CASE WHEN COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL THEN 'MISSING' ELSE 'PRESENT' END
UNION ALL SELECT N'RECEIPT_LABEL_COLUMN',
       CASE WHEN COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL THEN 'MISSING' ELSE 'PRESENT' END
UNION ALL SELECT N'ALLOCATION_TABLE',
       CASE WHEN OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL THEN 'MISSING' ELSE 'PRESENT' END
UNION ALL SELECT N'RECEIPT_HU_TRIGGER',
       CASE WHEN OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL THEN 'MISSING' ELSE 'PRESENT' END
UNION ALL SELECT N'ALLOCATION_APPEND_ONLY_TRIGGER',
       CASE WHEN OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL THEN 'MISSING' ELSE 'PRESENT' END
UNION ALL SELECT N'HELPER_RECEIPT_LINE_PARAMETER',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') AND name=N'@ReceiptLineId') THEN 'PRESENT' ELSE 'MISSING' END
UNION ALL SELECT N'HELPER_LABEL_TEMPLATE_PARAMETER',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') AND name=N'@LabelTemplateCode') THEN 'PRESENT' ELSE 'MISSING' END
UNION ALL SELECT N'DELIVERY_ALLOW_PARTIAL',
       CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') AND name=N'@AllowPartial')
             AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) LIKE N'%@AllowPartial=@AllowPartial%' THEN 'OK' ELSE 'CHECK' END
UNION ALL SELECT N'OPERATION_POST_LABEL_GATE',
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%59954%'
             AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) LIKE N'%FVN_HU_OPERATION_POST%' THEN 'OK' ELSE 'CHECK' END;

SELECT c.name AS ColumnName,TYPE_NAME(c.user_type_id) AS DataType,c.is_nullable
FROM sys.columns c
WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
  AND c.name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId')
ORDER BY c.name;

SELECT fk.name AS ForeignKeyName,OBJECT_NAME(fk.parent_object_id) AS ParentTable,
       OBJECT_NAME(fk.referenced_object_id) AS ReferencedTable
FROM sys.foreign_keys fk
WHERE fk.parent_object_id IN(OBJECT_ID(N'MES.FVN_ComponentReceiptLine'),
                             OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation'))
  AND fk.name LIKE N'FK_FVN_ComponentReceipt%';

SELECT name AS IndexName,OBJECT_NAME(object_id) AS TableName
FROM sys.indexes
WHERE object_id IN(OBJECT_ID(N'MES.FVN_ComponentReceiptLine'),
                   OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
  AND name IN(N'UX_FVN_ComponentReceiptLine_ReceivedHU',N'UX_FVN_HandlingUnitContent_OneLotPerHU');

SELECT COUNT_BIG(*) AS HUContentMultiRowCount
FROM
(
    SELECT HandlingUnitId
    FROM MES.FVN_HandlingUnitContent
    GROUP BY HandlingUnitId
    HAVING COUNT_BIG(*)>1
) d;
