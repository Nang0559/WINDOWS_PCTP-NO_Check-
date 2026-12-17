/*
  050 - Read-only delivery and QR evidence audit from staged B7R2 payloads.
  Does not create delivery headers, resolve LOTs, or post inventory.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65060,N'Run only in FVN_PCTP.',1;

DECLARE @RunId uniqueidentifier=NULL; -- paste RunId from 010
IF @RunId IS NULL THROW 65061,N'Set @RunId before running 050.',1;
IF NOT EXISTS(SELECT 1 FROM SyncData.Run WHERE RunId=@RunId AND RunStatus IN('STAGED','VALIDATED','REJECTED'))
    THROW 65062,N'RunId must be a completed staging run.',1;

/* Delivery document quality and summary */
;WITH D AS
(
 SELECT
   SourceKey,
   JSON_VALUE(PayloadJson,N'$.STT') AS STT,
   JSON_VALUE(PayloadJson,N'$.MAHANG') AS MAHANG,
   JSON_VALUE(PayloadJson,N'$.LOT') AS LOT,
   JSON_VALUE(PayloadJson,N'$.SOLUONG') AS SOLUONG_RAW,
   JSON_VALUE(PayloadJson,N'$.NGAYGIAO') AS NGAYGIAO_RAW,
   JSON_VALUE(PayloadJson,N'$.GIOGIAO') AS GIOGIAO,
   JSON_VALUE(PayloadJson,N'$.STATUS') AS STATUS,
   JSON_VALUE(PayloadJson,N'$.TTPHIEU') AS TTPHIEU,
   JSON_VALUE(PayloadJson,N'$.NHAMAY') AS NHAMAY,
   JSON_VALUE(PayloadJson,N'$.PO_NO') AS PO_NO,
   JSON_VALUE(PayloadJson,N'$.PO_ITEM') AS PO_ITEM
 FROM SyncData.SourceRow
 WHERE RunId=@RunId AND SourceTable=N'LUUPHIEUGIAOHANG'
)
SELECT COUNT_BIG(*) AS DeliveryEvidenceRows,
       COUNT(DISTINCT STT) AS DistinctSTT,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(MAHANG)),N'') IS NULL THEN 1 ELSE 0 END) AS MissingPartCode,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(LOT)),N'') IS NULL THEN 1 ELSE 0 END) AS MissingLotText,
       SUM(CASE WHEN TRY_CONVERT(int,SOLUONG_RAW) IS NULL THEN 1 ELSE 0 END) AS InvalidQuantity,
       SUM(CASE WHEN TRY_CONVERT(int,SOLUONG_RAW)<0 THEN 1 ELSE 0 END) AS NegativeQuantity,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(NGAYGIAO_RAW)),N'') IS NOT NULL
                     AND TRY_CONVERT(datetime2,NGAYGIAO_RAW) IS NULL THEN 1 ELSE 0 END) AS InvalidDeliveryDate,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(PO_NO)),N'') IS NULL THEN 1 ELSE 0 END) AS MissingPoNo,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(PO_ITEM)),N'') IS NULL THEN 1 ELSE 0 END) AS MissingPoItem
FROM D;

/* Rows needing human review: display source key and exact legacy values */
SELECT TOP(500) SourceKey,
       JSON_VALUE(PayloadJson,N'$.STT') AS STT,
       JSON_VALUE(PayloadJson,N'$.MAHANG') AS MAHANG,
       JSON_VALUE(PayloadJson,N'$.TENHANG') AS TENHANG,
       JSON_VALUE(PayloadJson,N'$.LOT') AS LOT,
       JSON_VALUE(PayloadJson,N'$.SOLUONG') AS SOLUONG,
       JSON_VALUE(PayloadJson,N'$.NGAYGIAO') AS NGAYGIAO,
       JSON_VALUE(PayloadJson,N'$.GIOGIAO') AS GIOGIAO,
       JSON_VALUE(PayloadJson,N'$.NHAMAY') AS NHAMAY,
       JSON_VALUE(PayloadJson,N'$.PO_NO') AS PO_NO,
       JSON_VALUE(PayloadJson,N'$.PO_ITEM') AS PO_ITEM,
       PayloadHash
FROM SyncData.SourceRow
WHERE RunId=@RunId AND SourceTable=N'LUUPHIEUGIAOHANG'
  AND
  (
       NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.MAHANG'))),N'') IS NULL
    OR NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.LOT'))),N'') IS NULL
    OR TRY_CONVERT(int,JSON_VALUE(PayloadJson,N'$.SOLUONG')) IS NULL
    OR TRY_CONVERT(int,JSON_VALUE(PayloadJson,N'$.SOLUONG'))<0
    OR (NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.NGAYGIAO'))),N'') IS NOT NULL
        AND TRY_CONVERT(datetime2,JSON_VALUE(PayloadJson,N'$.NGAYGIAO')) IS NULL)
  )
ORDER BY SourceKey;

/* QR evidence summary; keep it as audit evidence, not an inventory movement */
SELECT COUNT_BIG(*) AS QrEvidenceRows,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.LOTFCC'))),N'') IS NULL THEN 1 ELSE 0 END) AS MissingFccLot,
       SUM(CASE WHEN NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson,N'$.LOTHVN'))),N'') IS NULL THEN 1 ELSE 0 END) AS MissingHvnLot,
       SUM(CASE WHEN TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLTEMFCC')) IS NULL THEN 1 ELSE 0 END) AS InvalidFccQty,
       SUM(CASE WHEN TRY_CONVERT(decimal(19,4),JSON_VALUE(PayloadJson,N'$.SLTEMHVN')) IS NULL THEN 1 ELSE 0 END) AS InvalidHvnQty
FROM SyncData.SourceRow
WHERE RunId=@RunId AND SourceTable=N'LUUDOCQRCODE';

SELECT TOP(500) SourceKey,
       JSON_VALUE(PayloadJson,N'$.MAFCC') AS MAFCC,
       JSON_VALUE(PayloadJson,N'$.LOTFCC') AS LOTFCC,
       JSON_VALUE(PayloadJson,N'$.MAHANGFCC') AS MAHANGFCC,
       JSON_VALUE(PayloadJson,N'$.SLTEMFCC') AS SLTEMFCC,
       JSON_VALUE(PayloadJson,N'$.LOTHVN') AS LOTHVN,
       JSON_VALUE(PayloadJson,N'$.MAHANGHVN') AS MAHANGHVN,
       JSON_VALUE(PayloadJson,N'$.SLTEMHVN') AS SLTEMHVN,
       JSON_VALUE(PayloadJson,N'$.STATUS') AS STATUS,
       JSON_VALUE(PayloadJson,N'$.KETQUA') AS KETQUA,
       JSON_VALUE(PayloadJson,N'$.NGAYXUAT') AS NGAYXUAT
FROM SyncData.SourceRow
WHERE RunId=@RunId AND SourceTable=N'LUUDOCQRCODE'
ORDER BY SourceKey;
GO
