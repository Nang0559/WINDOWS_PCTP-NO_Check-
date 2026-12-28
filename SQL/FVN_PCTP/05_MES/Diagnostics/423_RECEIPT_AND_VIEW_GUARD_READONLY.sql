/* CHỈ ĐỌC: chạy trước/sau triển khai lô 1. */
SET NOCOUNT ON;
DECLARE @Def nvarchar(max)=ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N'');
SELECT CASE WHEN CHARINDEX(N'RemainderTemNo',@Def)>0 THEN 1 ELSE 0 END AS Has414,
       CASE WHEN CHARINDEX(N'423_BEGIN',@Def)>0 THEN 1 ELSE 0 END AS Has423,
       CASE WHEN COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SourceTemNo') IS NULL
              OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainderTemNo') IS NULL THEN 0 ELSE 1 END AS HasTemNoColumns,
       CASE WHEN OBJECT_ID(N'MES.vw_FVN_ComponentTemStatus',N'V') IS NULL THEN 0 ELSE 1 END AS HasTemStatusView;
/* Tem đang chờ nhận mà chưa PRINTED: 423 sẽ chặn, cần in trước. */
SELECT c.ComponentLotId,c.SiteCode,c.LotNo,c.TemNo,c.HandlingUnitId
FROM MES.FVN_ComponentLot c
WHERE c.Status IN('ISSUED','PARTIALLY_RECEIVED') AND c.HandlingUnitId IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType='HU'
                 AND p.LabelSubjectId=c.HandlingUnitId AND p.QrPayloadSnapshot=c.QrPayload AND p.PrintStatus='PRINTED')
ORDER BY c.SiteCode,c.LotNo,c.TemNo;
