/*
  Migration 310 PRECHECK - READ ONLY
  SQL Server 2016 compatible.
  No DDL/DML, no transactions, no flag changes, no data repair.
  Run before 310_MES_HandlingUnitMultiLotComponentIssuePosting.sql.
*/
SET NOCOUNT ON;

IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'G31000_DATABASE' AS Code,N'BLOCKER' AS Status,1 AS ViolationOrMissingCount,
           N'Current database must be FVN_PCTP.' AS Description,DB_NAME() AS Detail;
    RETURN;
END;

;WITH Checks AS
(
    SELECT N'G31001_LEDGER_309_PRESENT' AS Code,
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309') THEN N'OK' ELSE N'BLOCKER' END AS Status,
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309') THEN 0 ELSE 1 END AS ViolationOrMissingCount,
           N'Migration 310 requires ledger 309.' AS Description,
           ISNULL((SELECT TOP(1) MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309'),N'309 missing') AS Detail
    UNION ALL
    SELECT N'G31002_LEDGER_310_ABSENT',
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310') THEN N'BLOCKER' ELSE N'OK' END,
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310') THEN 1 ELSE 0 END,
           N'Migration 310 must not already be recorded.',
           ISNULL((SELECT TOP(1) MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310'),N'310 absent')
    UNION ALL
    SELECT N'G31003_REQUIRED_OBJECTS',
           CASE WHEN
               OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NOT NULL
               AND OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NOT NULL
               AND OBJECT_ID(N'MES.ufn_FVN_ComponentLotFifoDate',N'FN') IS NOT NULL
             THEN N'OK' ELSE N'BLOCKER' END,
           CASE WHEN
               OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NOT NULL
               AND OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
               AND OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NOT NULL
               AND OBJECT_ID(N'MES.ufn_FVN_ComponentLotFifoDate',N'FN') IS NOT NULL
             THEN 0 ELSE 1 END,
           N'Objects required by migration 310 must exist.',
           CONCAT(N'PublicProc=',ISNULL(CONVERT(nvarchar(20),OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')),N'NULL'),
                  N'; WipView=',ISNULL(CONVERT(nvarchar(20),OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V')),N'NULL'),
                  N'; Posting=',ISNULL(CONVERT(nvarchar(20),OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U')),N'NULL'),
                  N'; PostingLine=',ISNULL(CONVERT(nvarchar(20),OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U')),N'NULL'))
    UNION ALL
    SELECT N'G31004_SINGLE_LOT_WORKER_ABSENT',
           CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NULL THEN N'OK' ELSE N'BLOCKER' END,
           CASE WHEN OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NULL THEN 0 ELSE 1 END,
           N'310 refuses to overwrite an existing worker when ledger 310 is absent.',
           ISNULL(CONVERT(nvarchar(20),OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P')),N'worker absent')
    UNION ALL
    SELECT N'G31005_LIVE_PROCEDURE_ANCHORS',
           CASE WHEN
               OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%THROW 60710%'
               AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@IdempotencyKey nvarchar(180)%'
               AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@PackedQty=b.EffectivePackedQty%'
             THEN N'OK' ELSE N'BLOCKER' END,
           CASE WHEN
               OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%THROW 60710%'
               AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@IdempotencyKey nvarchar(180)%'
               AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@PackedQty=b.EffectivePackedQty%'
             THEN 0 ELSE 1 END,
           N'Exact anchors required by 310 to clone the live public procedure safely.',
           CONCAT(N'Throw60710=',CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%THROW 60710%' THEN N'PASS' ELSE N'FAIL' END,
                  N'; Idempotency180=',CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@IdempotencyKey nvarchar(180)%' THEN N'PASS' ELSE N'FAIL' END,
                  N'; EffectivePackedQty=',CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@PackedQty=b.EffectivePackedQty%' THEN N'PASS' ELSE N'FAIL' END)
    UNION ALL
    SELECT N'G31006_POSTING_LEDGER_COLUMNS',
           CASE WHEN
               COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'MultiLotPostId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'OperationCode') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'IdempotencyKey') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestFingerprint') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'HandlingUnitId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'SiteCode') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestedQty') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'CreatedBy') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'MultiLotPostId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'LineNo') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'MaterialLotId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'AllocatedQty') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'ChildIdempotencyKey') IS NOT NULL
             THEN N'OK' ELSE N'BLOCKER' END,
           CASE WHEN
               COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'MultiLotPostId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'OperationCode') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'IdempotencyKey') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestFingerprint') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'HandlingUnitId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'SiteCode') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestedQty') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'CreatedBy') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'MultiLotPostId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'LineNo') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'MaterialLotId') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'AllocatedQty') IS NOT NULL
               AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'ChildIdempotencyKey') IS NOT NULL
             THEN 0 ELSE 1 END,
           N'Migration 310 consumes these columns from migration 309.',
           N'Posting/PostingLine required-column contract'
    UNION ALL
    SELECT N'G31007_FEATURE_FLAG_STILL_BLOCK',
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE' AND FlagValue='BLOCK')
                THEN N'OK' ELSE N'WARN' END,
           CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE' AND FlagValue='BLOCK')
                THEN 0 ELSE 0 END,
           N'310 does not change the flag; expected cutover posture remains BLOCK.',
           ISNULL((SELECT TOP(1) FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),N'flag missing')
)
SELECT Code,Status,ViolationOrMissingCount,Description,Detail
FROM Checks
ORDER BY Code;

SELECT N'RESULT' AS Item,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309')
             AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
             AND OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NOT NULL
             AND OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NULL
             AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%THROW 60710%'
             AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@IdempotencyKey nvarchar(180)%'
             AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%@PackedQty=b.EffectivePackedQty%'
             AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestFingerprint') IS NOT NULL
             AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'ChildIdempotencyKey') IS NOT NULL
           THEN N'CAN_RUN_310_CANDIDATE' ELSE N'CAN_RUN_310=NO' END AS Result,
       (SELECT COUNT(*) FROM
          (SELECT 1 AS x WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309')
           UNION ALL SELECT 1 WHERE EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
           UNION ALL SELECT 1 WHERE OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NULL
           UNION ALL SELECT 1 WHERE OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NULL
           UNION ALL SELECT 1 WHERE OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NULL
           UNION ALL SELECT 1 WHERE OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NULL
           UNION ALL SELECT 1 WHERE OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NOT NULL
           UNION ALL SELECT 1 WHERE OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) NOT LIKE N'%THROW 60710%'
           UNION ALL SELECT 1 WHERE OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) NOT LIKE N'%@IdempotencyKey nvarchar(180)%'
           UNION ALL SELECT 1 WHERE OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) NOT LIKE N'%@PackedQty=b.EffectivePackedQty%'
           UNION ALL SELECT 1 WHERE COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPosting',N'RequestFingerprint') IS NULL
           UNION ALL SELECT 1 WHERE COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'ChildIdempotencyKey') IS NULL) b) AS BlockingCount;
GO
