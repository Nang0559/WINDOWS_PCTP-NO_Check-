/*
  Read-only PRECHECK for migration 301.
  Run before 301_MES_HandlingUnitPhase1ForwardRepair.sql.
  No DDL, DML, session context, or transaction changes.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
    SELECT N'DATABASE' AS CheckName,N'FAIL' AS Result,DB_NAME() AS Detail;
ELSE
    SELECT N'DATABASE' AS CheckName,N'OK' AS Result,DB_NAME() AS Detail;

SELECT N'MIGRATION_LEDGER' AS CheckName,MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('299','300','301')
ORDER BY MigrationVersion;

SELECT N'PHASE1_CONTROL' AS CheckName,ControlId,PhaseStatus,CutoverAtUtc,CutoverBy,UpdatedAtUtc
FROM MES.FVN_HandlingUnitPhase1Control
WHERE ControlId=1;

SELECT v.ObjectName,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN N'MISSING' ELSE N'PRESENT' END AS ObjectState
FROM (VALUES
 (N'MES.FVN_ComponentReceiptLine',N'U'),
 (N'MES.FVN_ComponentLot',N'U'),
 (N'MES.FVN_HandlingUnit',N'U'),
 (N'MES.FVN_HandlingUnitContent',N'U'),
 (N'MES.FVN_HandlingUnitLifecycle',N'U'),
 (N'MES.FVN_HandlingUnitLifecycleTransition',N'U'),
 (N'MES.FVN_HandlingUnitLabelPrint',N'U'),
 (N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U'),
 (N'MES.usp_FVN_HandlingUnit_Transition',N'P'),
 (N'MES.usp_FVN_Delivery_Preflight',N'P'),
 (N'MES.usp_FVN_Delivery_Confirm',N'P'),
 (N'MES.usp_FVN_ComponentReceipt_Post',N'P'),
 (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Post',N'P'),
 (N'MES.tr_FVN_HUOperation_CommandGuard',N'TR')
) v(ObjectName,ObjectType)
ORDER BY v.ObjectName;

SELECT N'RECEIPT_LINE_COLUMN' AS CheckName,c.name AS ColumnName,t.name AS DataType,c.max_length,c.is_nullable
FROM sys.columns c
JOIN sys.types t ON t.user_type_id=c.user_type_id
WHERE c.object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
  AND c.name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId');

SELECT N'LIVE_API_PARAMETER' AS CheckName,OBJECT_SCHEMA_NAME(p.object_id)+N'.'+OBJECT_NAME(p.object_id) AS ObjectName,
       p.name AS ParameterName,TYPE_NAME(p.user_type_id) AS DataType,p.max_length
FROM sys.parameters p
WHERE p.object_id IN
(
 OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm'),
 OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')
)
ORDER BY ObjectName,p.parameter_id;
GO
