/*
  Staging inventory and duplicate-key diagnostics.
  Set @RunId to the RunId returned by 010.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65020, N'Run this report only in FVN_PCTP.', 1;
DECLARE @RunId uniqueidentifier = NULL; -- required: paste RunId from extraction
IF @RunId IS NULL
    THROW 65021, N'Set @RunId before running this report.', 1;

SELECT r.RunId,r.SourceDatabase,r.TargetDatabase,r.SiteCode,r.WarehouseCode,r.RackName,
       r.RunMode,r.RunStatus,r.StartedAtUtc,r.CompletedAtUtc,r.StartedBy,r.Notes
FROM SyncData.Run r WHERE r.RunId=@RunId;

SELECT SourceTable,COUNT_BIG(*) AS StagedRows,
       COUNT(DISTINCT CONVERT(varchar(64),PayloadHash,2)) AS DistinctPayloads,
       MIN(ExtractedAtUtc) AS FirstExtractedAtUtc,MAX(ExtractedAtUtc) AS LastExtractedAtUtc
FROM SyncData.SourceRow WHERE RunId=@RunId
GROUP BY SourceTable ORDER BY SourceTable;

SELECT SourceTable,SourceKey,COUNT_BIG(*) AS DuplicateRows
FROM SyncData.SourceRow WHERE RunId=@RunId
GROUP BY SourceTable,SourceKey HAVING COUNT_BIG(*)>1
ORDER BY SourceTable,SourceKey;

SELECT RejectCode,COUNT_BIG(*) AS RejectCount
FROM SyncData.Reject WHERE RunId=@RunId
GROUP BY RejectCode ORDER BY RejectCode;
GO
