/* Read only. Which staging rows make IFS.usp_ApplySyncBatch stop with "Duplicate source business key found in staging" (51201).
   Same key and same comparison as the procedure: (EntityName, SiteCode, PartNo, EngChgLevel, BomTypeDb, AlternativeNo, LineItemNo),
   SQL Server collation (case-insensitive, trailing spaces ignored). Run in FVN_PCTP. Default batch = the latest FAILED one. */
SET NOCOUNT ON;
DECLARE @SyncBatchId bigint = (SELECT TOP (1) SyncBatchId FROM IFS.FVN_SyncBatch WHERE Status = 'FAILED' ORDER BY SyncBatchId DESC);
SELECT @SyncBatchId AS CheckedBatchId;

SELECT EntityName, SiteCode, PartNo, AlternativeNo, COUNT(*) AS DuplicateCount,
       COUNT(DISTINCT SourceHash) AS DistinctPayloads,
       COUNT(DISTINCT PartNo COLLATE Latin1_General_BIN2) AS DistinctExactSpellings,
       MIN(SourceRowKey) AS SampleObjKey
FROM IFS.FVN_SyncStageRow
WHERE SyncBatchId = @SyncBatchId
GROUP BY EntityName, SiteCode, PartNo, EngChgLevel, BomTypeDb, AlternativeNo, LineItemNo,
         CASE WHEN EntityName = 'SALES_PART_CROSS_REF' THEN LTRIM(RTRIM(JSON_VALUE(PayloadJson, '$.CUSTOMER_PART_NO'))) END
HAVING COUNT(*) > 1
ORDER BY EntityName, SiteCode, PartNo;
/* DistinctPayloads = 1 : the same row came twice from the IFS view (the application now keeps one for SALES_PART / SALES_PART_CROSS_REF).
   DistinctExactSpellings > 1 : keys that differ only by case / trailing space in Oracle; SQL Server cannot keep both - fix the code in IFS. */

SELECT TOP (50) s.EntityName, s.SiteCode, s.PartNo, s.AlternativeNo, s.SourceRowKey, s.SourceObjVersion,
       JSON_VALUE(s.PayloadJson, '$.CUSTOMER_PART_NO') AS CustomerPartNo, JSON_VALUE(s.PayloadJson, '$.PART_NO') AS PayloadPartNo
FROM IFS.FVN_SyncStageRow AS s
WHERE s.SyncBatchId = @SyncBatchId
  AND EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow AS d
              WHERE d.SyncBatchId = s.SyncBatchId AND d.EntityName = s.EntityName AND d.SiteCode = s.SiteCode AND d.PartNo = s.PartNo
                AND ISNULL(d.AlternativeNo, '') = ISNULL(s.AlternativeNo, '') AND ISNULL(d.EngChgLevel, '') = ISNULL(s.EngChgLevel, '')
                AND ISNULL(d.BomTypeDb, '') = ISNULL(s.BomTypeDb, '') AND ISNULL(d.LineItemNo, -1) = ISNULL(s.LineItemNo, -1)
                AND (s.EntityName <> 'SALES_PART_CROSS_REF'
                     OR LTRIM(RTRIM(JSON_VALUE(d.PayloadJson, '$.CUSTOMER_PART_NO'))) = LTRIM(RTRIM(JSON_VALUE(s.PayloadJson, '$.CUSTOMER_PART_NO'))))
                AND d.SyncStageRowId <> s.SyncStageRowId)
ORDER BY s.EntityName, s.SiteCode, s.PartNo;
