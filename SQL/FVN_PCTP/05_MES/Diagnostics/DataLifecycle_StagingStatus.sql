/*
 Data Lifecycle - IFS staging status (Phase 2, part B).
 READ-ONLY diagnostic. No DDL, DML, cleanup or locks beyond normal reads. SQL Server 2016 / compatibility 130.

 IFS.FVN_SyncStageRow is TECHNICAL staging, not MES business history (see MES_DATA_LIFECYCLE_ARCHITECTURE.md section 5).
 This script only MEASURES: size, growth, which batches own the rows, and whether anything already deletes stage rows.
 It does not propose or execute a retention policy (Gate B is not approved).

 Parameter: @MeasurePayloadBytes = 1 reads every PayloadJson value (LOB pages) to get exact byte totals;
            set 0 to skip it on a busy server (sizes then come from allocation statistics only).
 Capture ALL result sets. Suggested: sqlcmd -W.
*/
SET NOCOUNT ON;
SET ANSI_WARNINGS OFF;
SET DEADLOCK_PRIORITY LOW;
SET LOCK_TIMEOUT 5000;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 63810, N'Staging status must run in FVN_PCTP.', 1;

DECLARE @MeasurePayloadBytes bit = 1;
DECLARE @AsOfUtc datetime2(7) = SYSUTCDATETIME();

SELECT DB_NAME() AS DatabaseName, @AsOfUtc AS ProfiledAtUtc, N'READ_ONLY' AS ExecutionMode;

IF OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL
BEGIN
    SELECT N'IFS.FVN_SyncStageRow / IFS.FVN_SyncBatch not found; nothing to measure.' AS StagingStatus;
    RETURN;
END;

-------------------------------------------------------------------------------
-- B1. Allocated size of the staging tables (all indexes), from allocation statistics.
-------------------------------------------------------------------------------
SELECT s.name AS SchemaName, t.name AS TableName,
       SUM(CASE WHEN ps.index_id IN (0,1) THEN ps.row_count ELSE 0 END) AS RowCountApprox,
       CONVERT(decimal(19,2), SUM(ps.reserved_page_count) * 8.0 / 1024.0) AS ReservedMB,
       CONVERT(decimal(19,2), SUM(ps.used_page_count) * 8.0 / 1024.0) AS UsedMB,
       CONVERT(decimal(19,2), SUM(CASE WHEN ps.index_id IN (0,1) THEN ps.in_row_data_page_count + ps.lob_used_page_count + ps.row_overflow_used_page_count ELSE 0 END) * 8.0 / 1024.0) AS TableDataMB
FROM sys.dm_db_partition_stats AS ps
INNER JOIN sys.tables AS t ON t.object_id = ps.object_id
INNER JOIN sys.schemas AS s ON s.schema_id = t.schema_id
WHERE s.name = N'IFS' AND t.name IN (N'FVN_SyncStageRow', N'FVN_SyncBatch', N'FVN_SyncError')
GROUP BY s.name, t.name
ORDER BY ReservedMB DESC;

-------------------------------------------------------------------------------
-- B2. Rows (and optionally payload bytes) by batch status and mode.
-------------------------------------------------------------------------------
IF @MeasurePayloadBytes = 1
    SELECT b.Status, b.SyncMode, COUNT_BIG(*) AS StageRows, COUNT(DISTINCT s.SyncBatchId) AS Batches,
           SUM(CONVERT(bigint, DATALENGTH(s.PayloadJson))) AS PayloadBytes,
           CONVERT(decimal(19,2), SUM(CONVERT(bigint, DATALENGTH(s.PayloadJson))) / 1048576.0) AS PayloadMB,
           AVG(CONVERT(bigint, DATALENGTH(s.PayloadJson))) AS AvgPayloadBytes,
           MAX(DATALENGTH(s.PayloadJson)) AS MaxPayloadBytes
    FROM IFS.FVN_SyncStageRow AS s
    INNER JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId = s.SyncBatchId
    GROUP BY b.Status, b.SyncMode
    ORDER BY b.Status, b.SyncMode;
ELSE
    SELECT b.Status, b.SyncMode, COUNT_BIG(*) AS StageRows, COUNT(DISTINCT s.SyncBatchId) AS Batches
    FROM IFS.FVN_SyncStageRow AS s
    INNER JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId = s.SyncBatchId
    GROUP BY b.Status, b.SyncMode
    ORDER BY b.Status, b.SyncMode;

-------------------------------------------------------------------------------
-- B3. Rows whose batch row is missing (orphans). Expected 0.
-------------------------------------------------------------------------------
SELECT COUNT_BIG(*) AS OrphanStageRows
FROM IFS.FVN_SyncStageRow AS s
WHERE NOT EXISTS (SELECT 1 FROM IFS.FVN_SyncBatch AS b WHERE b.SyncBatchId = s.SyncBatchId);

-------------------------------------------------------------------------------
-- B4. Growth: rows staged per UTC day. Shows whether every batch re-stages whole entities.
-------------------------------------------------------------------------------
SELECT CONVERT(date, s.StagedAtUtc) AS StagedDateUtc,
       COUNT_BIG(*) AS StageRows,
       COUNT(DISTINCT s.SyncBatchId) AS Batches
FROM IFS.FVN_SyncStageRow AS s
GROUP BY CONVERT(date, s.StagedAtUtc)
ORDER BY StagedDateUtc DESC;

-------------------------------------------------------------------------------
-- B5. Size of one batch per entity: if the MAX is close to the table total for that entity,
--     each batch is a full snapshot and growth is rows-per-batch x batches.
-------------------------------------------------------------------------------
SELECT x.EntityName,
       COUNT(*) AS BatchesWithRows,
       MIN(x.Rows_) AS MinRowsPerBatch,
       MAX(x.Rows_) AS MaxRowsPerBatch,
       AVG(x.Rows_) AS AvgRowsPerBatch,
       SUM(x.Rows_) AS TotalRows
FROM (SELECT SyncBatchId, EntityName, COUNT_BIG(*) AS Rows_
      FROM IFS.FVN_SyncStageRow GROUP BY SyncBatchId, EntityName) AS x
GROUP BY x.EntityName
ORDER BY TotalRows DESC;

-------------------------------------------------------------------------------
-- B6. Growth estimate. An ESTIMATE from the observed span, not a forecast of future batches.
-------------------------------------------------------------------------------
;WITH span AS
(
    SELECT COUNT_BIG(*) AS TotalRows,
           MIN(StagedAtUtc) AS FirstStagedAtUtc,
           MAX(StagedAtUtc) AS LastStagedAtUtc
    FROM IFS.FVN_SyncStageRow
),
sz AS
(
    SELECT SUM(ps.reserved_page_count) * 8.0 / 1024.0 AS ReservedMB
    FROM sys.dm_db_partition_stats AS ps
    WHERE ps.object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow')
)
SELECT span.TotalRows, span.FirstStagedAtUtc, span.LastStagedAtUtc,
       DATEDIFF(day, span.FirstStagedAtUtc, span.LastStagedAtUtc) + 1 AS SpanDays,
       CONVERT(decimal(19,1), span.TotalRows * 1.0 / NULLIF(DATEDIFF(day, span.FirstStagedAtUtc, span.LastStagedAtUtc) + 1, 0)) AS AvgRowsPerDay,
       CONVERT(decimal(19,2), sz.ReservedMB) AS ReservedMB,
       CONVERT(decimal(19,3), sz.ReservedMB * 1024.0 / NULLIF(span.TotalRows, 0)) AS KBPerRowReserved,
       CONVERT(decimal(19,2), sz.ReservedMB / NULLIF(DATEDIFF(day, span.FirstStagedAtUtc, span.LastStagedAtUtc) + 1, 0)) AS ReservedMBPerDay,
       CONVERT(decimal(19,2), sz.ReservedMB / NULLIF(DATEDIFF(day, span.FirstStagedAtUtc, span.LastStagedAtUtc) + 1, 0) * 365.0 / 1024.0) AS ProjectedGBPerYearIfUnpurged
FROM span CROSS JOIN sz;

-------------------------------------------------------------------------------
-- B7. Batches that never finished, and failed batches with their error evidence.
-------------------------------------------------------------------------------
SELECT b.SyncBatchId, b.Status, b.SyncMode, b.StartedAtUtc, b.CompletedAtUtc,
       DATEDIFF(hour, b.StartedAtUtc, COALESCE(b.CompletedAtUtc, @AsOfUtc)) AS AgeHours,
       (SELECT COUNT_BIG(*) FROM IFS.FVN_SyncStageRow AS s WHERE s.SyncBatchId = b.SyncBatchId) AS StageRows,
       CASE WHEN OBJECT_ID(N'IFS.FVN_SyncError', N'U') IS NULL THEN NULL
            ELSE (SELECT COUNT_BIG(*) FROM IFS.FVN_SyncError AS e WHERE e.SyncBatchId = b.SyncBatchId) END AS ErrorRows
FROM IFS.FVN_SyncBatch AS b
WHERE b.Status NOT IN (N'APPLIED')
ORDER BY b.StartedAtUtc DESC, b.SyncBatchId DESC;

-------------------------------------------------------------------------------
-- B8. Does any procedure already delete from the staging tables? (static text search, informational)
-------------------------------------------------------------------------------
SELECT s.name AS SchemaName, o.name AS ObjectName, o.type_desc AS ObjectType,
       CASE WHEN CHARINDEX(N'FVN_SYNCSTAGEROW', UPPER(m.definition)) > 0 THEN 1 ELSE 0 END AS MentionsStageRow
FROM sys.sql_modules AS m
INNER JOIN sys.objects AS o ON o.object_id = m.object_id
INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE CHARINDEX(N'FVN_SYNCSTAGEROW', UPPER(m.definition)) > 0
  AND (CHARINDEX(N'DELETE', UPPER(m.definition)) > 0 OR CHARINDEX(N'TRUNCATE', UPPER(m.definition)) > 0)
ORDER BY s.name, o.name;

SELECT N'READ_ONLY: no schema or business data was changed.' AS StagingStatusResult, @AsOfUtc AS ProfiledAtUtc;
GO
