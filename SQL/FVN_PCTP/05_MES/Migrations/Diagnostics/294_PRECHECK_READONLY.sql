/*
 Read-only precheck for migration 294.
 Run only after migration 293 has been reviewed and applied.
 No DDL, no writes, no assumptions about production data.
*/
SET NOCOUNT ON;
SELECT @@VERSION AS SqlServerVersion,
       DB_NAME() AS DatabaseName,
       compatibility_level AS CompatibilityLevel
FROM sys.databases WHERE name=DB_NAME();

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('293','294')
ORDER BY TRY_CONVERT(int,MigrationVersion);

SELECT v.ObjectName,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN 0 ELSE 1 END AS ExistsFlag
FROM (VALUES
 (N'MES.FVN_SchemaMigration','U'),
 (N'MES.FVN_HandlingUnit','U'),
 (N'MES.FVN_HandlingUnitLabelPrint','U'),
 (N'MES.usp_FVN_HandlingUnit_LabelPrintRequest','P'),
 (N'MES.usp_FVN_HandlingUnit_LabelPrintComplete','P'),
 (N'MES.usp_FVN_HandlingUnit_LabelPrintHistory','P')
) v(ObjectName,ObjectType);

IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NOT NULL
BEGIN
    SELECT PrintPurpose,PrintStatus,ReprintReason,PreviousLabelDisposition,COUNT_BIG(*) AS RowCount
    FROM MES.FVN_HandlingUnitLabelPrint
    GROUP BY PrintPurpose,PrintStatus,ReprintReason,PreviousLabelDisposition
    ORDER BY PrintPurpose,PrintStatus,ReprintReason,PreviousLabelDisposition;

    SELECT COUNT_BIG(*) AS HuCount,
           COUNT_BIG(CASE WHEN p.LabelPrintId IS NOT NULL THEN 1 END) AS HuWithPrintHistory
    FROM MES.FVN_HandlingUnit h
    LEFT JOIN MES.FVN_HandlingUnitLabelPrint p ON p.HandlingUnitId=h.HandlingUnitId;
END;

SELECT CASE
         WHEN DB_NAME()<>N'FVN_PCTP' THEN N'WRONG_DATABASE'
         WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293') THEN N'BLOCKED_293_NOT_APPLIED'
         WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294') THEN N'ALREADY_APPLIED'
         WHEN OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL THEN N'BLOCKED_MISSING_LABEL_PRINT_TABLE'
         ELSE N'PRECHECK_PASSED_REVIEW_OUTPUT_BEFORE_APPLY'
       END AS Migration294Gate;
