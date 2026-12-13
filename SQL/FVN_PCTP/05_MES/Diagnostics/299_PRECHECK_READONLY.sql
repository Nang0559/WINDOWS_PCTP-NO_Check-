/*
 Read-only precheck for migration 299.
 No DDL, no DML, no ledger writes.
 Run only against FVN_PCTP after reconciling migrations 296-298.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'DATABASE' AS CheckName,N'FAIL' AS Result,DB_NAME() AS Detail;
    RETURN;
END;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
BEGIN
    SELECT N'REQUIRED_BASE_SCHEMA' AS CheckName,N'MISSING' AS Result,
           N'Ledger hoặc bảng nền chưa có; không chạy tiếp precheck 299.' AS Detail;
    RETURN;
END;

SELECT CheckName,Result,Detail
FROM
(
    SELECT N'LEDGER_297' AS CheckName,
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THEN 'OK' ELSE 'MISSING' END AS Result,
           N'Migration 297 phải có trong ledger.' AS Detail
    UNION ALL
    SELECT N'LEDGER_298',
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298') THEN 'OK' ELSE 'MISSING' END,
           N'Migration 298 phải có trong ledger.'
    UNION ALL
    SELECT N'LEDGER_299',
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299') THEN 'ALREADY_APPLIED' ELSE 'NOT_APPLIED' END,
           N'299 chưa được ghi ledger trước khi chạy.'
    UNION ALL
    SELECT N'REQUIRED_OBJECTS',
           CASE WHEN OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NOT NULL
                  AND OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NOT NULL
                  AND OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NOT NULL
                  AND OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NOT NULL
                  AND OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P') IS NOT NULL
                THEN 'OK' ELSE 'MISSING' END,
           N'Các bảng/thủ tục nền của 297.'
    UNION ALL
    SELECT N'SHIPPED_AT_COLUMN',
           CASE WHEN COL_LENGTH(N'MES.FVN_HandlingUnit',N'ShippedAtUtc') IS NOT NULL THEN 'OK' ELSE 'MISSING' END,
           N'Cột do migration 156 cung cấp.'
    UNION ALL
    SELECT N'TERMINAL_SEALED_HU',
           CASE WHEN EXISTS
                (SELECT 1 FROM MES.FVN_HandlingUnit h
                 JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                 WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
                   AND h.HandlingUnitStatus='SEALED')
                THEN 'NEEDS_REPAIR' ELSE 'OK' END,
           N'299 sẽ đồng bộ các HU này sang VOID/SHIPPED.'
    UNION ALL
    SELECT N'OPERATION_BAD_SITE',
           CASE WHEN EXISTS
                (SELECT 1 FROM MES.FVN_HandlingUnitOperationLine l
                 JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
                 JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
                 WHERE h.SiteCode<>o.SiteCode)
                THEN 'FAIL' ELSE 'OK' END,
           N'Mọi HU trong chứng từ phải cùng Site với chứng từ.'
    UNION ALL
    SELECT N'OPERATION_MULTI_PART',
           CASE WHEN EXISTS
                (SELECT l.OperationId FROM MES.FVN_HandlingUnitOperationLine l
                 JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
                 WHERE o.OperationType IN('SPLIT','MERGE')
                 GROUP BY l.OperationId HAVING COUNT(DISTINCT l.PartNo)>1)
                THEN 'FAIL' ELSE 'OK' END,
           N'Mỗi chứng từ SPLIT/MERGE chỉ được có một PartNo.'
) q
ORDER BY CheckName;

SELECT l.LifecycleState,h.HandlingUnitStatus,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
GROUP BY l.LifecycleState,h.HandlingUnitStatus
ORDER BY l.LifecycleState,h.HandlingUnitStatus;

SELECT o.OperationId,o.SiteCode,o.OperationType,o.OperationStatus,
       COUNT(DISTINCT CASE WHEN l.LineRole='SOURCE' THEN l.HandlingUnitId END) AS SourceHuCount,
       COUNT(DISTINCT CASE WHEN l.LineRole='OUTPUT' THEN l.HandlingUnitId END) AS OutputHuCount,
       COUNT(DISTINCT l.PartNo) AS PartCount
FROM MES.FVN_HandlingUnitOperation o
LEFT JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=o.OperationId
GROUP BY o.OperationId,o.SiteCode,o.OperationType,o.OperationStatus
ORDER BY o.OperationId;
