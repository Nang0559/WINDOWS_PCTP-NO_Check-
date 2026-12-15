/*
 Read-only profile for the V1 fallback in LotCodeHelper.StripCounterAndQty(string) and for the layout-aware
 LotNoLayoutReader.TryStripLabelSuffix. Run in FVN_PCTP on a copy of production data (or production, it only reads).

 Question answered: for every printed label / scanned LOT stored in the system, does
   LEN(value) = layout total length            (bare LOT)
   LEN(value) = layout total length + 8        (LOT + counter(4) + quantity(4), last 8 characters numeric)
 hold for exactly one published/retired GENERATED layout of the Site? Everything else is returned as UNMATCHED and
 must be reviewed (for example 21-27 character tem, or values longer than 28) before layout-less callers are removed.

 No rows are changed. Targets that do not exist in the database are skipped.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 55790,N'Run this diagnostic in FVN_PCTP.',1;

IF OBJECT_ID(N'tempdb..#LayoutTotals') IS NOT NULL DROP TABLE #LayoutTotals;

/* Declare the temp-table schema explicitly. This avoids stale SELECT INTO metadata
   when this diagnostic is rerun in the same SSMS session after a prior script version. */
CREATE TABLE #LayoutTotals
(
    SiteCode nvarchar(20) NOT NULL,
    LotType nvarchar(20) NOT NULL,
    LayoutId bigint NOT NULL,
    VersionNo int NOT NULL,
    LayoutStatus nvarchar(20) NOT NULL,
    TotalLength int NOT NULL,
    Signature nvarchar(1000) NOT NULL
);

INSERT #LayoutTotals(SiteCode,LotType,LayoutId,VersionNo,LayoutStatus,TotalLength,Signature)
SELECT l.SiteCode,l.LotType,l.LayoutId,l.VersionNo,l.LayoutStatus,
       CONVERT(int,SUM(CONVERT(int,s.SegmentLength))) TotalLength,
       /* Same signature = same segment structure; equal-length layouts with the same signature are NOT ambiguous. */
       CONVERT(nvarchar(1000),STUFF((SELECT ','+s2.SegmentCode+':'+CONVERT(varchar(5),s2.SegmentLength)
              FROM MES.FVN_LotNoLayoutSegment s2 WHERE s2.LayoutId=l.LayoutId ORDER BY s2.SequenceNo
              FOR XML PATH('')),1,1,'')) Signature
FROM MES.FVN_LotNoLayout l
JOIN MES.FVN_LotNoLayoutSegment s ON s.LayoutId=l.LayoutId
WHERE l.LayoutMode='GENERATED' AND l.LayoutStatus IN('PUBLISHED','RETIRED')
GROUP BY l.SiteCode,l.LotType,l.LayoutId,l.VersionNo,l.LayoutStatus;

SELECT SiteCode,LotType,LayoutId,VersionNo,LayoutStatus,TotalLength,Signature FROM #LayoutTotals ORDER BY SiteCode,LotType,VersionNo;

IF OBJECT_ID(N'tempdb..#Values') IS NOT NULL DROP TABLE #Values;
CREATE TABLE #Values(SourceName varchar(60) NOT NULL,ValueText varchar(200) NOT NULL);

IF OBJECT_ID(N'MES.FVN_ProductionOrderLabel',N'U') IS NOT NULL
    INSERT #Values(SourceName,ValueText)
    SELECT 'MES.FVN_ProductionOrderLabel.LabelNo',LTRIM(RTRIM(LabelNo)) FROM MES.FVN_ProductionOrderLabel WHERE LabelNo IS NOT NULL;
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
    INSERT #Values(SourceName,ValueText)
    SELECT 'MES.FVN_MaterialLot.LotNo',LTRIM(RTRIM(ml.LotNo))
    FROM MES.FVN_MaterialLot ml
    LEFT JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
    WHERE ml.LotNo IS NOT NULL AND ISNULL(l.LayoutMode,'GENERATED')<>'EXTERNAL';
IF OBJECT_ID(N'dbo.STOCKTP',N'U') IS NOT NULL AND COL_LENGTH(N'dbo.STOCKTP',N'LOT') IS NOT NULL
    EXEC(N'INSERT #Values(SourceName,ValueText) SELECT ''dbo.STOCKTP.LOT'',LTRIM(RTRIM(LOT)) FROM dbo.STOCKTP WHERE LOT IS NOT NULL;');
IF OBJECT_ID(N'dbo.DOCQRCODE',N'U') IS NOT NULL AND COL_LENGTH(N'dbo.DOCQRCODE',N'LOTFCC') IS NOT NULL
    EXEC(N'INSERT #Values(SourceName,ValueText) SELECT ''dbo.DOCQRCODE.LOTFCC'',LTRIM(RTRIM(LOTFCC)) FROM dbo.DOCQRCODE WHERE LOTFCC IS NOT NULL;');

/* 1) Length distribution per source. */
SELECT SourceName,LEN(ValueText) ValueLength,COUNT_BIG(*) RowCounts
FROM #Values GROUP BY SourceName,LEN(ValueText) ORDER BY SourceName,LEN(ValueText);

/* 2) Classification against every layout total (across all sites: a hit on several layouts means the length alone is ambiguous). */
;WITH m AS
(
  SELECT v.SourceName,v.ValueText,t.SiteCode,t.LotType,t.LayoutId,t.Signature,t.TotalLength,
         CASE WHEN LEN(v.ValueText)=t.TotalLength THEN 'BARE_LOT'
              WHEN LEN(v.ValueText)=t.TotalLength+8
                   AND RIGHT(v.ValueText,8) NOT LIKE '%[^0-9]%' THEN 'LOT_PLUS_COUNTER_QTY' END MatchKind
  FROM #Values v
  JOIN #LayoutTotals t ON LEN(v.ValueText) IN(t.TotalLength,t.TotalLength+8)
),
hits AS
(
  SELECT SourceName,ValueText,COUNT(DISTINCT Signature) LayoutHits,MIN(MatchKind) MatchKind
  FROM m WHERE MatchKind IS NOT NULL GROUP BY SourceName,ValueText
)
SELECT v.SourceName,
       CASE WHEN h.ValueText IS NULL THEN 'UNMATCHED'
            WHEN h.LayoutHits>1 THEN 'AMBIGUOUS_STRUCTURES_NEED_LAYOUTID'
            ELSE h.MatchKind END Classification,
       COUNT_BIG(*) RowCounts,MIN(LEN(v.ValueText)) MinLength,MAX(LEN(v.ValueText)) MaxLength
FROM #Values v
LEFT JOIN hits h ON h.SourceName=v.SourceName AND h.ValueText=v.ValueText
GROUP BY v.SourceName,
         CASE WHEN h.ValueText IS NULL THEN 'UNMATCHED' WHEN h.LayoutHits>1 THEN 'AMBIGUOUS_STRUCTURES_NEED_LAYOUTID' ELSE h.MatchKind END
ORDER BY v.SourceName,Classification;

/* 3) Sample of values that no layout explains: these are the 21-27 and >28 character labels still to be decided. */
;WITH matched AS
(
  SELECT DISTINCT v.SourceName,v.ValueText
  FROM #Values v JOIN #LayoutTotals t ON LEN(v.ValueText)=t.TotalLength
     OR (LEN(v.ValueText)=t.TotalLength+8 AND RIGHT(v.ValueText,8) NOT LIKE '%[^0-9]%')
)
SELECT TOP(200) v.SourceName,v.ValueText,LEN(v.ValueText) ValueLength
FROM #Values v
WHERE NOT EXISTS(SELECT 1 FROM matched x WHERE x.SourceName=v.SourceName AND x.ValueText=v.ValueText)
ORDER BY LEN(v.ValueText),v.SourceName,v.ValueText;

/* 4) LOTs whose stored layout is EXTERNAL (RAW/PACK supplier or component LOTs, for example 261126A0023A01IP1-1).
      They are opaque strings by design: no 20/28 rule and no '-N' quantity split may be applied to them. */
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
BEGIN
  SELECT ml.SiteCode,ml.LotType,l.LayoutMode,LEN(ml.LotNo) LotLength,COUNT_BIG(*) RowCounts,
         SUM(CASE WHEN ml.LotNo LIKE '%-[0-9]%' AND ml.LotNo NOT LIKE '%-%-%' THEN 1 ELSE 0 END) EndsWithDashNumber
  FROM MES.FVN_MaterialLot ml JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
  WHERE l.LayoutMode='EXTERNAL'
  GROUP BY ml.SiteCode,ml.LotType,l.LayoutMode,LEN(ml.LotNo)
  ORDER BY ml.SiteCode,ml.LotType,LEN(ml.LotNo);
END;
