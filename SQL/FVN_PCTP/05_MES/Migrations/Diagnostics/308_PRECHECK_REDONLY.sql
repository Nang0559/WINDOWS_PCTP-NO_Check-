/* Chỉ đọc: liệt kê đối tượng mà migration 300 phải tạo nhưng DB hiện thiếu. Không có dòng nào = đủ. */
SET NOCOUNT ON;
SELECT N'MISSING_COLUMN' AS Kind,v.TableName,v.ColumnName AS Name
FROM (VALUES (N'MES.FVN_HandlingUnitOperation',N'CancelledBy'),(N'MES.FVN_HandlingUnitOperation',N'CancelledAtUtc'),
             (N'MES.FVN_HandlingUnitOperation',N'CancelReason'),(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy'),
             (N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId'),(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId')) v(TableName,ColumnName)
WHERE COL_LENGTH(v.TableName,v.ColumnName) IS NULL
UNION ALL
SELECT N'MISSING_OBJECT',v.ObjectName,v.ObjectType
FROM (VALUES (N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U'),(N'MES.FVN_HandlingUnitPhase1Control',N'U'),
             (N'MES.FVN_HandlingUnitMaterialEvent',N'U'),(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P'),
             (N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'),(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P'),
             (N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P'),(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V')) v(ObjectName,ObjectType)
WHERE OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL;
SELECT N'RECORDED_MIGRATIONS' AS Kind,MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion BETWEEN '293' AND '308' ORDER BY MigrationVersion;