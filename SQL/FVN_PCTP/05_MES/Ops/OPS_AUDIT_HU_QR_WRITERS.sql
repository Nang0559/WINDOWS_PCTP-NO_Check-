/* OPS_AUDIT_HU_QR_WRITERS
   Read-only inventory of SQL modules and SQL Agent steps related to HU QR issuance.
   Covers legacy and canonical QR families, allocator/STT functions, HU tables,
   indirect issuer calls, consumers, and lifecycle triggers.
   This script does not ALTER modules, rewrite definitions, or update data.
   Run in FVN_PCTP with VIEW DEFINITION permission. */
SET NOCOUNT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 65460, N'Chỉ chạy trong FVN_PCTP.', 1;

/* 1. SQL modules: deliberately broad candidate search, not limited to FVN-HU:. */
;WITH M AS
(
    SELECT
        s.name AS SchemaName,
        o.name AS ObjectName,
        o.type_desc AS ObjectType,
        m.definition,
        CASE WHEN CHARINDEX(N'usp_FVN_HandlingUnit_AllocateQr', m.definition) > 0 THEN 1 ELSE 0 END AS CallsSharedAllocator,
        CASE WHEN CHARINDEX(N'usp_FVN_Tem_NextTemNo', m.definition) > 0 THEN 1 ELSE 0 END AS CallsTemSequence,
        CASE WHEN CHARINDEX(N'ufn_FVN_BuildTemQr', m.definition) > 0 THEN 1 ELSE 0 END AS CallsQrBuilder,
        CASE WHEN CHARINDEX(N'FVN-HU:', m.definition) > 0 THEN 1 ELSE 0 END AS ContainsLegacyHuPrefix,
        CASE WHEN CHARINDEX(N'FVNFG|', m.definition) > 0
                   OR CHARINDEX(N'FVN|', m.definition) > 0
                   OR CHARINDEX(N'FVNWIP|', m.definition) > 0
             THEN 1 ELSE 0 END AS ContainsCanonicalPrefix,
        CASE WHEN CHARINDEX(N'FVN_HandlingUnit', m.definition) > 0
                   OR CHARINDEX(N'HandlingUnitUid', m.definition) > 0
                   OR CHARINDEX(N'QrPayload', m.definition) > 0
             THEN 1 ELSE 0 END AS ReferencesHuOrQr,
        CASE WHEN CHARINDEX(N'INSERT', UPPER(m.definition)) > 0
                   AND CHARINDEX(N'FVN_HandlingUnit', m.definition) > 0
                   AND CHARINDEX(N'QrPayload', m.definition) > 0
             THEN 1 ELSE 0 END AS PossibleHuQrInsert,
        CASE WHEN CHARINDEX(N'UPDATE', UPPER(m.definition)) > 0
                   AND CHARINDEX(N'FVN_HandlingUnit', m.definition) > 0
                   AND CHARINDEX(N'QrPayload', m.definition) > 0
             THEN 1 ELSE 0 END AS PossibleHuQrUpdate,
        CASE WHEN CHARINDEX(N'usp_FVN_HandlingUnit_Create', m.definition) > 0
                   OR CHARINDEX(N'usp_FVN_HandlingUnitOperation_CreateOutput', m.definition) > 0
                   OR CHARINDEX(N'usp_FVN_FgHU_SplitMulti', m.definition) > 0
                   OR CHARINDEX(N'usp_FVN_ComponentTem_Split', m.definition) > 0
                   OR CHARINDEX(N'usp_FVN_ComponentLot_SyncTemHandlingUnit', m.definition) > 0
             THEN 1 ELSE 0 END AS CallsKnownHuIssuer,
        CASE WHEN CHARINDEX(N'Scan', o.name) > 0
                   OR CHARINDEX(N'Parse', o.name) > 0
                   OR CHARINDEX(N'Delivery', o.name) > 0
                   OR CHARINDEX(N'QrPayload', m.definition) > 0
                   OR CHARINDEX(N'HandlingUnitUid', m.definition) > 0
             THEN 1 ELSE 0 END AS HasConsumerSignals
    FROM sys.sql_modules AS m
    JOIN sys.objects AS o ON o.object_id = m.object_id
    JOIN sys.schemas AS s ON s.schema_id = o.schema_id
    WHERE m.definition IS NOT NULL
      AND
      (
             CHARINDEX(N'FVN-HU:', m.definition) > 0
          OR CHARINDEX(N'FVNFG|', m.definition) > 0
          OR CHARINDEX(N'FVN|', m.definition) > 0
          OR CHARINDEX(N'FVNWIP|', m.definition) > 0
          OR CHARINDEX(N'usp_FVN_HandlingUnit_AllocateQr', m.definition) > 0
          OR CHARINDEX(N'usp_FVN_Tem_NextTemNo', m.definition) > 0
          OR CHARINDEX(N'ufn_FVN_BuildTemQr', m.definition) > 0
          OR CHARINDEX(N'FVN_HandlingUnit', m.definition) > 0
          OR CHARINDEX(N'HandlingUnitUid', m.definition) > 0
      )
),
C AS
(
    SELECT *,
        CASE
            WHEN CallsSharedAllocator = 1 THEN N'SHARED_ALLOCATOR_CALLER'
            WHEN CallsTemSequence = 1 OR CallsQrBuilder = 1
                 OR PossibleHuQrInsert = 1 OR PossibleHuQrUpdate = 1
                THEN N'POSSIBLE_DIRECT_QR_ISSUER'
            WHEN CallsKnownHuIssuer = 1 THEN N'POSSIBLE_INDIRECT_QR_ISSUER'
            WHEN ObjectType = N'SQL_TRIGGER' THEN N'LIFECYCLE_TRIGGER_REVIEW'
            WHEN HasConsumerSignals = 1 THEN N'POSSIBLE_QR_CONSUMER'
            ELSE N'REVIEW_HU_QR_REFERENCE'
        END AS AuditDisposition
    FROM M
)
SELECT
    SchemaName,
    ObjectName,
    ObjectType,
    AuditDisposition,
    CallsSharedAllocator,
    CallsTemSequence,
    CallsQrBuilder,
    CallsKnownHuIssuer,
    PossibleHuQrInsert,
    PossibleHuQrUpdate,
    ContainsLegacyHuPrefix,
    ContainsCanonicalPrefix,
    ReferencesHuOrQr,
    LEFT(REPLACE(REPLACE(definition, CHAR(13), N' '), CHAR(10), N' '), 1800) AS DefinitionSample
FROM C
ORDER BY
    CASE AuditDisposition
        WHEN N'POSSIBLE_DIRECT_QR_ISSUER' THEN 1
        WHEN N'SHARED_ALLOCATOR_CALLER' THEN 2
        WHEN N'POSSIBLE_INDIRECT_QR_ISSUER' THEN 3
        WHEN N'LIFECYCLE_TRIGGER_REVIEW' THEN 4
        WHEN N'POSSIBLE_QR_CONSUMER' THEN 5
        ELSE 6
    END,
    SchemaName,
    ObjectName;

/* 2. SQL Agent job steps: same broad token coverage. */
BEGIN TRY
    SELECT
        j.name AS JobName,
        s.step_id,
        s.step_name,
        CASE WHEN CHARINDEX(N'usp_FVN_HandlingUnit_AllocateQr', s.command) > 0 THEN 1 ELSE 0 END AS CallsSharedAllocator,
        CASE WHEN CHARINDEX(N'usp_FVN_Tem_NextTemNo', s.command) > 0 THEN 1 ELSE 0 END AS CallsTemSequence,
        CASE WHEN CHARINDEX(N'ufn_FVN_BuildTemQr', s.command) > 0 THEN 1 ELSE 0 END AS CallsQrBuilder,
        CASE
            WHEN CHARINDEX(N'usp_FVN_HandlingUnit_AllocateQr', s.command) > 0
              OR CHARINDEX(N'usp_FVN_Tem_NextTemNo', s.command) > 0
              OR CHARINDEX(N'ufn_FVN_BuildTemQr', s.command) > 0
                THEN N'POSSIBLE_DIRECT_QR_ISSUER'
            WHEN CHARINDEX(N'usp_FVN_HandlingUnit_Create', s.command) > 0
              OR CHARINDEX(N'usp_FVN_HandlingUnitOperation_CreateOutput', s.command) > 0
              OR CHARINDEX(N'usp_FVN_FgHU_SplitMulti', s.command) > 0
              OR CHARINDEX(N'usp_FVN_ComponentTem_Split', s.command) > 0
                THEN N'POSSIBLE_INDIRECT_QR_ISSUER'
            ELSE N'REVIEW_JOB_STEP'
        END AS AuditDisposition,
        LEFT(REPLACE(REPLACE(s.command, CHAR(13), N' '), CHAR(10), N' '), 1800) AS CommandSample
    FROM msdb.dbo.sysjobsteps AS s
    JOIN msdb.dbo.sysjobs AS j ON j.job_id = s.job_id
    WHERE CHARINDEX(N'FVN-HU:', s.command) > 0
       OR CHARINDEX(N'FVNFG|', s.command) > 0
       OR CHARINDEX(N'FVN|', s.command) > 0
       OR CHARINDEX(N'FVNWIP|', s.command) > 0
       OR CHARINDEX(N'usp_FVN_HandlingUnit_AllocateQr', s.command) > 0
       OR CHARINDEX(N'usp_FVN_Tem_NextTemNo', s.command) > 0
       OR CHARINDEX(N'ufn_FVN_BuildTemQr', s.command) > 0
       OR CHARINDEX(N'usp_FVN_HandlingUnit_Create', s.command) > 0
       OR CHARINDEX(N'usp_FVN_HandlingUnitOperation_CreateOutput', s.command) > 0
       OR CHARINDEX(N'usp_FVN_FgHU_SplitMulti', s.command) > 0
       OR CHARINDEX(N'usp_FVN_ComponentTem_Split', s.command) > 0
    ORDER BY j.name, s.step_id;
END TRY
BEGIN CATCH
    SELECT
        N'Không đọc được SQL Agent jobs; cần quyền đọc msdb hoặc kiểm tra job thủ công.' AS AgentAuditWarning,
        ERROR_MESSAGE() AS ErrorDetail;
END CATCH;
