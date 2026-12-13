/* Read-only precheck for migration 299. No writes. Run after 297 and 298. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;
SELECT N'297_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'298_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298') THEN N'OK' ELSE N'MISSING' END AS Result;

SELECT N'SHIPPED_AT_COLUMN' AS CheckName,
       CASE WHEN COL_LENGTH(N'MES.FVN_HandlingUnit',N'ShippedAtUtc') IS NOT NULL THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'PHYSICAL_STATUS_COUNT' AS CheckName,HandlingUnitStatus,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit GROUP BY HandlingUnitStatus;
SELECT N'LIFECYCLE_STATE_COUNT' AS CheckName,LifecycleState,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnitLifecycle GROUP BY LifecycleState;

SELECT N'TERMINAL_OR_HOLD_STILL_SEALED' AS CheckName,h.HandlingUnitId,h.QrPayload,l.LifecycleState,h.HandlingUnitStatus
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
  AND h.HandlingUnitStatus='SEALED';

SELECT N'HU_WITHOUT_LIFECYCLE' AS CheckName,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);
SELECT N'OPEN_OPERATION_DOCUMENTS' AS CheckName,OperationStatus,COUNT_BIG(*) AS DocumentCount
FROM MES.FVN_HandlingUnitOperation GROUP BY OperationStatus;

SELECT N'LEGACY_OPEN_TRANSFORMS' AS CheckName,N'FVN_HandlingUnitSplitMerge' AS SourceTable,COUNT_BIG(*) AS OpenCount
FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_TRANSFORMS',N'FVN_ComponentLotCombine',COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_TRANSFORMS',N'FVN_FgLotCombine',COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN';

SELECT N'REQUIRED_299_OBJECTS' AS CheckName,v.ObjectName,v.ObjectType,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN N'MISSING' ELSE N'OK' END AS Result
FROM (VALUES
 (N'MES.FVN_HandlingUnitLifecycle',N'U'),
 (N'MES.FVN_HandlingUnitLifecycleEvent',N'U'),
 (N'MES.FVN_HandlingUnitOperation',N'U'),
 (N'MES.FVN_HandlingUnitOperationLine',N'U'),
 (N'MES.usp_FVN_HandlingUnit_Transition',N'P'),
 (N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')
) v(ObjectName,ObjectType);
GO
