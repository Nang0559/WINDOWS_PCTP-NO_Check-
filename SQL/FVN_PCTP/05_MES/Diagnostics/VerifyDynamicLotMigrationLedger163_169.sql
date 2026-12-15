/*
 Read-only verification for Dynamic LOT migrations on one FVN_PCTP database.
 Run this script separately on each environment/database.
 It does NOT apply, repair, or mark any migration.
 The migration registry stores version/name only; presence cannot prove historical execution order.
 Expected deployment order: 163 -> 164 -> 166 -> 167 -> 165 -> 168 -> 169.
*/
SET NOCOUNT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 55990, N'Run this diagnostic only in database FVN_PCTP.', 1;

IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 55991, N'MES.FVN_SchemaMigration is missing.', 1;

DECLARE @Expected TABLE
(
    ApplyOrder int NOT NULL,
    MigrationVersion varchar(10) NOT NULL,
    ExpectedName nvarchar(200) NOT NULL
);

INSERT @Expected(ApplyOrder, MigrationVersion, ExpectedName)
VALUES
 (1,'163',N'Dynamic LOT layout foundation'),
 (2,'164',N'Dynamic production LOT generator and writers'),
 (3,'166',N'Repair dynamic LOT migration 164'),
 (4,'167',N'Repair LOT layout preview FormatCode'),
 (5,'165',N'LOT layout lifecycle and permission'),
 (6,'168',N'LOT layout publish guard and label LOT'),
 (7,'169',N'LOT layout hardening, retire gate and DB57 seed');

SELECT
    e.ApplyOrder,
    e.MigrationVersion,
    e.ExpectedName,
    CASE WHEN m.MigrationVersion IS NULL THEN N'MISSING' ELSE N'RECORDED' END AS LedgerStatus,
    m.MigrationName AS RecordedName
FROM @Expected e
LEFT JOIN MES.FVN_SchemaMigration m
    ON m.MigrationVersion = e.MigrationVersion
ORDER BY e.ApplyOrder;

-- Migration 162 is independent of the 163-169 layout sequence.
SELECT
    '162' AS MigrationVersion,
    CASE WHEN EXISTS
    (
        SELECT 1 FROM MES.FVN_SchemaMigration
        WHERE MigrationVersion = '162'
    ) THEN N'RECORDED' ELSE N'MISSING' END AS LedgerStatus,
    CASE WHEN OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate', N'P') IS NULL
         THEN N'MISSING' ELSE N'PRESENT' END AS ScanProcedureStatus,
    (
        SELECT COUNT(*)
        FROM sys.parameters
        WHERE object_id = OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate', N'P')
          AND name IN (N'@ParsedPartNo',N'@ParsedLotNo',N'@ParsedOrderNo',N'@Pairing')
    ) AS Migration162ParameterCount;

-- Read-only object postconditions for the dynamic LOT path.
SELECT
    v.CheckCode,
    v.CheckDescription,
    CASE WHEN v.IsPresent = 1 THEN N'PASS' ELSE N'FAIL' END AS CheckStatus
FROM
(
    SELECT 'LOT_LAYOUT_TABLE' AS CheckCode, N'MES.FVN_LotNoLayout exists' AS CheckDescription,
           CONVERT(bit, CASE WHEN OBJECT_ID(N'MES.FVN_LotNoLayout',N'U') IS NOT NULL THEN 1 ELSE 0 END) AS IsPresent
    UNION ALL
    SELECT 'LOT_LAYOUT_SEGMENTS', N'MES.FVN_LotNoLayoutSegment exists',
           CONVERT(bit, CASE WHEN OBJECT_ID(N'MES.FVN_LotNoLayoutSegment',N'U') IS NOT NULL THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'READ_SEGMENTS_FUNCTION', N'MES.ufn_FVN_LotNo_ReadSegments exists',
           CONVERT(bit, CASE WHEN OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'IF') IS NOT NULL
                                  OR OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'TF') IS NOT NULL THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'PUBLISH_ASSERT', N'MES.usp_FVN_LotNoLayout_AssertPublishable exists',
           CONVERT(bit, CASE WHEN OBJECT_ID(N'MES.usp_FVN_LotNoLayout_AssertPublishable',N'P') IS NOT NULL THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'READINESS_SET', N'MES.usp_FVN_LotLayoutReadiness_Set exists',
           CONVERT(bit, CASE WHEN OBJECT_ID(N'MES.usp_FVN_LotLayoutReadiness_Set',N'P') IS NOT NULL THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'PUBLISHED_UNIQUE_INDEX', N'Filtered unique published-layout index exists',
           CONVERT(bit, CASE WHEN EXISTS
             (SELECT 1 FROM sys.indexes
              WHERE object_id=OBJECT_ID(N'MES.FVN_LotNoLayout')
                AND name=N'UX_FVN_LotNoLayout_Published_Effective') THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'LABEL_CAPACITY', N'ProductionOrderLabel.LabelNo supports varchar(128) or wider',
           CONVERT(bit, CASE WHEN EXISTS
             (SELECT 1 FROM sys.columns
              WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOrderLabel')
                AND name=N'LabelNo' AND max_length>=128) THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'DYNAMIC_SCAN_FILTER', N'Delivery scan uses layout segment reader',
           CONVERT(bit, CASE WHEN CHARINDEX
             (N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',
              OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'))) > 0
             THEN 1 ELSE 0 END)
    UNION ALL
    SELECT 'STORED_LABEL_LOT', N'Production label builder reads stored ProductionLot LOT (migration 168)',
           CONVERT(bit, CASE WHEN CHARINDEX
             (N'/*LOT_LABEL_STORED_168*/',
              OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P'))) > 0
             THEN 1 ELSE 0 END)
) v
ORDER BY v.CheckCode;

SELECT
    N'IMPORTANT' AS NoteType,
    N'Ledger rows confirm recorded versions only; they do not prove execution order, successful postconditions at the time, or that each environment has the same procedure definitions. Review missing/failed checks and compare OBJECT_DEFINITION before promotion.' AS Note;
