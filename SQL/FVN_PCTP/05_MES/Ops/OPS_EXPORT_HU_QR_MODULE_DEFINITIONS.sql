/* OPS_EXPORT_HU_QR_MODULE_DEFINITIONS
   Read-only export of live module definitions flagged by OPS_AUDIT_HU_QR_WRITERS.
   Run in FVN_PCTP. Does not modify procedures, triggers, data, or prefix switches.
   In SSMS: Results to Grid; set Maximum Characters Retrieved for non-XML data to 65535.
   Copy/export the Definition column for the listed objects if a forward migration is required. */
SET NOCOUNT ON;
SET TEXTSIZE 2147483647;
IF DB_NAME()<>N'FVN_PCTP'
    THROW 65470,N'Chỉ chạy trong FVN_PCTP.',1;

DECLARE @Objects table(SchemaName sysname NOT NULL,ObjectName sysname NOT NULL,PRIMARY KEY(SchemaName,ObjectName));
INSERT @Objects(SchemaName,ObjectName)
VALUES
 (N'MES',N'tr_FVN_DeliveryAllocation_HULifecycle'),
 (N'MES',N'tr_FVN_HandlingUnitMaterialEvent_Lifecycle'),
 (N'MES',N'tr_FVN_ProductionOutputReceipt_HULifecycle'),
 (N'MES',N'usp_FVN_ComponentTem_Split'),
 (N'MES',N'usp_FVN_Delivery_ScanAndAllocate'),
 (N'MES',N'usp_FVN_Delivery_ScanMultiLotHandlingUnit'),
 (N'MES',N'usp_FVN_FgHU_SplitMulti'),
 (N'MES',N'usp_FVN_FgManualCombine'),
 (N'MES',N'usp_FVN_HandlingUnit_Create'),
 (N'MES',N'usp_FVN_ComponentLot_SyncTemHandlingUnit'),
 (N'MES',N'usp_FVN_HandlingUnitOperation_CreateOutput');

SELECT
    o.SchemaName,
    o.ObjectName,
    so.type_desc AS ObjectType,
    so.create_date,
    so.modify_date,
    CASE WHEN sm.definition LIKE N'%usp_FVN_HandlingUnit_AllocateQr%' THEN 1 ELSE 0 END AS CallsSharedAllocator,
    sm.definition AS FullDefinition
FROM @Objects o
LEFT JOIN sys.schemas ss ON ss.name=o.SchemaName
LEFT JOIN sys.objects so ON so.schema_id=ss.schema_id AND so.name=o.ObjectName
LEFT JOIN sys.sql_modules sm ON sm.object_id=so.object_id
ORDER BY o.SchemaName,o.ObjectName;

SELECT
    p.name AS ProcedureName,
    prm.parameter_id,
    prm.name AS ParameterName,
    TYPE_NAME(prm.user_type_id) AS ParameterType,
    prm.max_length,
    prm.is_output
FROM sys.procedures p
JOIN sys.schemas s ON s.schema_id=p.schema_id
JOIN sys.parameters prm ON prm.object_id=p.object_id
WHERE s.name=N'MES'
  AND p.name IN
  (
    N'usp_FVN_ComponentTem_Split',
    N'usp_FVN_Delivery_ScanAndAllocate',
    N'usp_FVN_Delivery_ScanMultiLotHandlingUnit',
    N'usp_FVN_FgHU_SplitMulti',
    N'usp_FVN_FgManualCombine',
    N'usp_FVN_HandlingUnit_Create',
    N'usp_FVN_ComponentLot_SyncTemHandlingUnit',
    N'usp_FVN_HandlingUnitOperation_CreateOutput',
    N'usp_FVN_HandlingUnit_AllocateQr'
  )
ORDER BY p.name,prm.parameter_id;
GO
