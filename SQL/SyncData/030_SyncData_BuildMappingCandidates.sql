/*
  030 - Build reviewable part and LOT mapping candidates from staged B7R2 data.
  IMPORTANT:
    - This script does not approve mappings and does not post inventory.
    - Exact code equality is only a candidate; a human must approve PartMap.
    - Canonical LOT convention: FVNFG|<legacy LOT>, preserving legacy LOT separately.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 65030, N'Run this script only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SyncData.SourceRow',N'U') IS NULL
   OR OBJECT_ID(N'SyncData.PartMap',N'U') IS NULL
   OR OBJECT_ID(N'SyncData.LotMap',N'U') IS NULL
    THROW 65031, N'Apply SyncData staging and extraction scripts first.', 1;

DECLARE @RunId uniqueidentifier = NULL; -- paste RunId returned by 010
IF @RunId IS NULL THROW 65032, N'Set @RunId before running 030.', 1;
IF NOT EXISTS (SELECT 1 FROM SyncData.Run WHERE RunId=@RunId AND RunStatus='STAGED')
    THROW 65033, N'RunId must refer to a STAGED extraction run.', 1;
IF OBJECT_ID(N'MES.FVN_IfsInventoryPart',N'U') IS NULL
    THROW 65034, N'MES.FVN_IfsInventoryPart is missing; apply required IFS/MES migrations first.', 1;

CREATE TABLE #LegacyPart
(
    LegacyPartCode nvarchar(100) NOT NULL PRIMARY KEY,
    EvidenceSource varchar(20) NOT NULL
);
INSERT #LegacyPart(LegacyPartCode,EvidenceSource)
SELECT DISTINCT LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.PART'))),'STOCKTP'
FROM SyncData.SourceRow s
WHERE s.RunId=@RunId AND s.SourceTable=N'STOCKTP'
  AND NULLIF(LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.PART'))),N'') IS NOT NULL;

IF EXISTS (SELECT 1 FROM SyncData.SourceRow WHERE RunId=@RunId AND SourceTable=N'B20Item')
BEGIN
    INSERT #LegacyPart(LegacyPartCode,EvidenceSource)
    SELECT x.Code,'B20Item'
    FROM
    (
        SELECT DISTINCT LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.Code'))) AS Code
        FROM SyncData.SourceRow
        WHERE RunId=@RunId AND SourceTable=N'B20Item'
    ) x
    WHERE x.Code IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM #LegacyPart p WHERE p.LegacyPartCode=x.Code);
END;

CREATE TABLE #ExactCandidate
(
    LegacyPartCode nvarchar(100) NOT NULL PRIMARY KEY,
    TargetPartNo nvarchar(100) NOT NULL
);
INSERT #ExactCandidate(LegacyPartCode,TargetPartNo)
SELECT p.LegacyPartCode, MIN(t.PartNo)
FROM #LegacyPart p
JOIN MES.FVN_IfsInventoryPart t
  ON t.SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
 AND t.PartNo=p.LegacyPartCode
GROUP BY p.LegacyPartCode
HAVING COUNT(DISTINCT t.PartNo)=1;

INSERT SyncData.PartMap(SiteCode,LegacyPartCode,TargetPartNo,MappingMethod,Approved,Note)
SELECT r.SiteCode,c.LegacyPartCode,c.TargetPartNo,'EXACT_PART',0,
       N'Candidate from exact legacy code = target PartNo; requires business approval.'
FROM #ExactCandidate c
CROSS JOIN SyncData.Run r
WHERE r.RunId=@RunId
  AND NOT EXISTS
  (
      SELECT 1 FROM SyncData.PartMap m
      WHERE m.SiteCode=r.SiteCode AND m.LegacyPartCode=c.LegacyPartCode
  );

INSERT SyncData.Reject(RunId,SourceSchema,SourceTable,SourceKey,RejectCode,RejectDetail)
SELECT @RunId,N'dbo',N'STOCKTP',p.LegacyPartCode,'PART_NO_EXACT_MATCH_NOT_FOUND',
       N'Không tìm thấy duy nhất PartNo đích trùng chính xác mã PART legacy. Cần đối chiếu B20Item/IFS và phê duyệt thủ công.'
FROM #LegacyPart p
WHERE NOT EXISTS (SELECT 1 FROM #ExactCandidate c WHERE c.LegacyPartCode=p.LegacyPartCode)
  AND NOT EXISTS
  (
      SELECT 1 FROM SyncData.Reject x
      WHERE x.RunId=@RunId AND x.SourceTable=N'STOCKTP'
        AND x.SourceKey=p.LegacyPartCode AND x.RejectCode='PART_NO_EXACT_MATCH_NOT_FOUND'
        AND x.ResolvedAtUtc IS NULL
  );

;WITH LegacyLots AS
(
    SELECT DISTINCT
        LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.PART'))) AS LegacyPartCode,
        LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.LOT'))) AS LegacyLotNo
    FROM SyncData.SourceRow s
    WHERE s.RunId=@RunId AND s.SourceTable=N'STOCKTP'
      AND NULLIF(LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.PART'))),N'') IS NOT NULL
      AND NULLIF(LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,N'$.LOT'))),N'') IS NOT NULL
)
INSERT SyncData.LotMap
(
    SiteCode,LegacyPartCode,LegacyLotNo,TargetPartNo,TargetLotNo,MappingStatus,Approved
)
SELECT r.SiteCode,l.LegacyPartCode,l.LegacyLotNo,m.TargetPartNo,
       CONCAT(N'FVNFG|',l.LegacyLotNo),
       CASE WHEN m.TargetPartNo IS NOT NULL AND LEN(CONCAT(N'FVNFG|',l.LegacyLotNo))<=120 THEN 'READY' ELSE 'PENDING' END,
       0
FROM LegacyLots l
CROSS JOIN SyncData.Run r
LEFT JOIN SyncData.PartMap m
  ON m.SiteCode=r.SiteCode AND m.LegacyPartCode=l.LegacyPartCode
WHERE r.RunId=@RunId
  AND NOT EXISTS
  (
      SELECT 1 FROM SyncData.LotMap x
      WHERE x.SiteCode=r.SiteCode AND x.LegacyPartCode=l.LegacyPartCode AND x.LegacyLotNo=l.LegacyLotNo
  );

INSERT SyncData.Reject(RunId,SourceSchema,SourceTable,SourceKey,RejectCode,RejectDetail)
SELECT @RunId,N'dbo',N'STOCKTP',CONCAT(l.LegacyPartCode,N'|',l.LegacyLotNo),
       CASE WHEN LEN(CONCAT(N'FVNFG|',l.LegacyLotNo))>120 THEN 'LOT_TOO_LONG' ELSE 'LOT_PART_MAP_MISSING' END,
       CASE WHEN LEN(CONCAT(N'FVNFG|',l.LegacyLotNo))>120
            THEN N'Canonical LOT vượt giới hạn 120 ký tự của MES.FVN_MaterialLot; không tự cắt chuỗi.'
            ELSE N'Chưa có PartMap cho mã PART legacy; LOT chưa thể được gán PartNo đích.' END
FROM
(
    SELECT DISTINCT LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.PART'))) AS LegacyPartCode,
                    LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.LOT'))) AS LegacyLotNo
    FROM SyncData.SourceRow
    WHERE RunId=@RunId AND SourceTable=N'STOCKTP'
) l
WHERE
  (
      LEN(CONCAT(N'FVNFG|',l.LegacyLotNo))>120
      OR NOT EXISTS (SELECT 1 FROM SyncData.PartMap m
                     WHERE m.SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
                       AND m.LegacyPartCode=l.LegacyPartCode)
  )
  AND NOT EXISTS
  (
      SELECT 1 FROM SyncData.Reject x
      WHERE x.RunId=@RunId AND x.SourceTable=N'STOCKTP'
        AND x.SourceKey=CONCAT(l.LegacyPartCode,N'|',l.LegacyLotNo)
        AND x.RejectCode IN('LOT_TOO_LONG','LOT_PART_MAP_MISSING')
        AND x.ResolvedAtUtc IS NULL
  );

SELECT N'PART_MAP_CANDIDATES' AS ResultSet, *
FROM SyncData.PartMap
WHERE SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
  AND LegacyPartCode IN (SELECT LegacyPartCode FROM #LegacyPart)
ORDER BY LegacyPartCode;

SELECT N'LOT_MAP_CANDIDATES' AS ResultSet, *
FROM SyncData.LotMap
WHERE SiteCode=(SELECT SiteCode FROM SyncData.Run WHERE RunId=@RunId)
ORDER BY LegacyPartCode,LegacyLotNo;

SELECT RejectCode,COUNT_BIG(*) AS RejectCount
FROM SyncData.Reject WHERE RunId=@RunId AND ResolvedAtUtc IS NULL
GROUP BY RejectCode ORDER BY RejectCode;
GO
