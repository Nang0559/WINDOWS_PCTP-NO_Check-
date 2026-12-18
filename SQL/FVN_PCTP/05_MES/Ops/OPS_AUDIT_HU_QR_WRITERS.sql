/* OPS_AUDIT_HU_QR_WRITERS
   Read-only inventory of SQL modules that still contain the legacy HU QR literal.
   This script does not ALTER modules, rewrite definitions, or update data.
   Run in FVN_PCTP with VIEW DEFINITION permission. */
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65460, N'Chỉ chạy trong FVN_PCTP.', 1;

;WITH M AS
(
    SELECT
        s.name AS SchemaName,
        o.name AS ObjectName,
        o.type_desc AS ObjectType,
        m.definition,
        CASE WHEN m.definition LIKE N'%usp_FVN_HandlingUnit_AllocateQr%' THEN 1 ELSE 0 END AS CallsSharedAllocator,
        CASE WHEN m.definition LIKE N'%FVN-HU:%' THEN 1 ELSE 0 END AS ContainsLegacyPrefix,
        CASE WHEN m.definition LIKE N'%INSERT%QrPayload%' OR m.definition LIKE N'%UPDATE%QrPayload%'
                   OR m.definition LIKE N'%SET%QrPayload%' OR m.definition LIKE N'%@QrPayload=%'
             THEN 1 ELSE 0 END AS PossibleQrWriter
    FROM sys.sql_modules m
    JOIN sys.objects o ON o.object_id=m.object_id
    JOIN sys.schemas s ON s.schema_id=o.schema_id
    WHERE m.definition LIKE N'%FVN-HU:%'
)
SELECT
    SchemaName, ObjectName, ObjectType,
    CallsSharedAllocator, PossibleQrWriter,
    CASE
        WHEN CallsSharedAllocator=1 THEN N'ALLOCATOR_CALL_PRESENT - inspect call path'
        WHEN PossibleQrWriter=1 THEN N'POSSIBLE_LEGACY_WRITER - migrate to shared allocator'
        ELSE N'LEGACY_LITERAL - classify reader/comment/writer manually'
    END AS AuditDisposition,
    LEFT(REPLACE(REPLACE(definition, CHAR(13), N' '), CHAR(10), N' '), 1200) AS DefinitionSample
FROM M
ORDER BY PossibleQrWriter DESC, CallsSharedAllocator, SchemaName, ObjectName;

BEGIN TRY
    SELECT
        j.name AS JobName,
        s.step_id,
        s.step_name,
        CASE WHEN s.command LIKE N'%usp_FVN_HandlingUnit_AllocateQr%' THEN 1 ELSE 0 END AS CallsSharedAllocator,
        LEFT(REPLACE(REPLACE(s.command, CHAR(13), N' '), CHAR(10), N' '), 1200) AS CommandSample
    FROM msdb.dbo.sysjobsteps s
    JOIN msdb.dbo.sysjobs j ON j.job_id=s.job_id
    WHERE s.command LIKE N'%FVN-HU:%'
       OR s.command LIKE N'%usp_FVN_HandlingUnit_AllocateQr%'
    ORDER BY j.name, s.step_id;
END TRY
BEGIN CATCH
    SELECT N'Không đọc được SQL Agent jobs; cần quyền đọc msdb hoặc kiểm tra job thủ công.' AS AgentAuditWarning,
           ERROR_MESSAGE() AS ErrorDetail;
END CATCH;
