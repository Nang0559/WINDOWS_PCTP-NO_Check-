/*
    Read-only audit: IFS SALES_PART_CROSS_REF duplicate staging rows and failed sync details.
    Target: FVN_PCTP / SQL Server 2016 (compatibility level 130).
    No INSERT / UPDATE / DELETE / DDL. Does not alter batches or staging rows.

    Optional: set @SyncBatchId to inspect one batch (for example 15).
    NULL means inspect every batch that has Cross Reference duplicate keys.
*/
SET NOCOUNT ON;
SET DEADLOCK_PRIORITY LOW;
SET LOCK_TIMEOUT 5000;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58000, 'Run this diagnostic only in FVN_PCTP.', 1;

IF OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SyncError', N'U') IS NULL
    THROW 58001, 'IFS.FVN_SyncBatch / FVN_SyncStageRow / FVN_SyncError is missing. Check migration 013 and IFS sync migrations.', 1;

DECLARE @SyncBatchId bigint = NULL; -- Example: 15. NULL = all batches.

PRINT '1. Original SyncError rows (message + full details) joined to batch metadata.';
SELECT
    e.SyncErrorId,
    e.SyncBatchId,
    b.SyncMode,
    b.Status AS BatchStatus,
    b.SelectedEntities,
    b.StartedAtUtc,
    b.CompletedAtUtc,
    b.ErrorSummary,
    e.EntityName,
    e.ErrorCode,
    e.ErrorMessage,
    e.ErrorDetails,
    e.LoggedAtUtc
FROM IFS.FVN_SyncError AS e
LEFT JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId = e.SyncBatchId
WHERE (@SyncBatchId IS NULL OR e.SyncBatchId = @SyncBatchId)
ORDER BY e.SyncBatchId, e.SyncErrorId;

PRINT '2. Failed batch overview: confirms which batch each of the eight errors belongs to.';
SELECT
    b.SyncBatchId,
    b.SyncMode,
    b.Status,
    b.SelectedEntities,
    b.StartedAtUtc,
    b.CompletedAtUtc,
    b.ErrorSummary,
    b.SalesPartRows,
    b.SalesPartCrossRefRows
FROM IFS.FVN_SyncBatch AS b
WHERE b.Status = 'FAILED'
  AND (@SyncBatchId IS NULL OR b.SyncBatchId = @SyncBatchId)
ORDER BY b.SyncBatchId;

PRINT '3. Duplicate Cross Reference business keys. AlternativeNo is CustomerNo by migration 097.';
;WITH DuplicateKeys AS
(
    SELECT
        s.SyncBatchId,
        s.SiteCode,
        s.AlternativeNo,
        s.PartNo,
        COUNT(*) AS DuplicateRows,
        COUNT(DISTINCT CONVERT(varchar(64), s.SourceHash, 2)) AS DistinctPayloadHashes,
        COUNT(DISTINCT s.SourceRowKey) AS DistinctObjKeys,
        COUNT(DISTINCT JSON_VALUE(s.PayloadJson, '$.CUSTOMER_PART_NO')) AS DistinctCustomerPartNos
    FROM IFS.FVN_SyncStageRow AS s
    WHERE s.EntityName = 'SALES_PART_CROSS_REF'
      AND (@SyncBatchId IS NULL OR s.SyncBatchId = @SyncBatchId)
    GROUP BY s.SyncBatchId, s.SiteCode, s.AlternativeNo, s.PartNo
    HAVING COUNT(*) > 1
)
SELECT
    d.SyncBatchId,
    d.SiteCode,
    d.AlternativeNo AS CustomerNo,
    d.PartNo AS CatalogNo,
    d.DuplicateRows,
    d.DistinctPayloadHashes,
    d.DistinctObjKeys,
    d.DistinctCustomerPartNos,
    CASE
        WHEN d.DistinctPayloadHashes = 1 THEN 'IDENTICAL_PAYLOAD_DUPLICATE'
        ELSE 'SAME_BUSINESS_KEY_DIFFERENT_PAYLOAD'
    END AS DuplicateClassification
FROM DuplicateKeys AS d
ORDER BY d.SyncBatchId, d.SiteCode, d.AlternativeNo, d.PartNo;

PRINT '4. Full source identity and relevant payload values for every duplicate Cross Reference key.';
;WITH DuplicateKeys AS
(
    SELECT
        s.SyncBatchId,
        s.SiteCode,
        s.AlternativeNo,
        s.PartNo
    FROM IFS.FVN_SyncStageRow AS s
    WHERE s.EntityName = 'SALES_PART_CROSS_REF'
      AND (@SyncBatchId IS NULL OR s.SyncBatchId = @SyncBatchId)
    GROUP BY s.SyncBatchId, s.SiteCode, s.AlternativeNo, s.PartNo
    HAVING COUNT(*) > 1
)
SELECT
    s.SyncBatchId,
    s.SyncStageRowId,
    s.SiteCode,
    s.AlternativeNo AS CustomerNo,
    s.PartNo AS CatalogNo,
    s.SourceRowKey AS ObjKey,
    s.SourceObjVersion AS ObjVersion,
    CONVERT(varchar(64), s.SourceHash, 2) AS SourceHashHex,
    JSON_VALUE(s.PayloadJson, '$.CUSTOMER_PART_NO') AS CustomerPartNo,
    JSON_VALUE(s.PayloadJson, '$.CUSTOMER_UNIT_MEAS') AS CustomerUnitMeas,
    JSON_VALUE(s.PayloadJson, '$.CONV_FACTOR') AS ConvFactor,
    JSON_VALUE(s.PayloadJson, '$.INVERTED_CONV_FACTOR') AS InvertedConvFactor,
    JSON_VALUE(s.PayloadJson, '$.DESCRIPTION') AS Description,
    s.PayloadJson
FROM IFS.FVN_SyncStageRow AS s
INNER JOIN DuplicateKeys AS d
    ON d.SyncBatchId = s.SyncBatchId
   AND d.SiteCode = s.SiteCode
   AND d.AlternativeNo = s.AlternativeNo
   AND d.PartNo = s.PartNo
WHERE s.EntityName = 'SALES_PART_CROSS_REF'
ORDER BY s.SyncBatchId, s.SiteCode, s.AlternativeNo, s.PartNo, s.SourceRowKey, s.SyncStageRowId;

PRINT '5. Cross Reference row totals by batch, including duplicate business-key counts.';
;WITH KeyCounts AS
(
    SELECT
        s.SyncBatchId,
        s.SiteCode,
        s.AlternativeNo,
        s.PartNo,
        COUNT(*) AS RowsPerBusinessKey
    FROM IFS.FVN_SyncStageRow AS s
    WHERE s.EntityName = 'SALES_PART_CROSS_REF'
      AND (@SyncBatchId IS NULL OR s.SyncBatchId = @SyncBatchId)
    GROUP BY s.SyncBatchId, s.SiteCode, s.AlternativeNo, s.PartNo
)
SELECT
    s.SyncBatchId,
    COUNT(*) AS StagedCrossRefRows,
    COUNT(DISTINCT s.SiteCode) AS SiteCount,
    SUM(CASE WHEN s.AlternativeNo IS NULL OR LTRIM(RTRIM(s.AlternativeNo)) = '' THEN 1 ELSE 0 END) AS MissingCustomerNoRows,
    SUM(CASE WHEN s.PartNo IS NULL OR LTRIM(RTRIM(s.PartNo)) = '' THEN 1 ELSE 0 END) AS MissingCatalogNoRows,
    (SELECT COUNT(*) FROM KeyCounts k WHERE k.SyncBatchId = s.SyncBatchId AND k.RowsPerBusinessKey > 1) AS DuplicateBusinessKeyCount
FROM IFS.FVN_SyncStageRow AS s
WHERE s.EntityName = 'SALES_PART_CROSS_REF'
  AND (@SyncBatchId IS NULL OR s.SyncBatchId = @SyncBatchId)
GROUP BY s.SyncBatchId
ORDER BY s.SyncBatchId;

PRINT 'Audit complete. All result sets are read-only; no source or target data was changed.';
