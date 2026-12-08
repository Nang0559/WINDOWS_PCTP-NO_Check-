/*
 Read-only verification for migration 226.
 Run after 226 and after each split/merge operation. No data is changed.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61290,'Run this diagnostic in FVN_PCTP.',1;

IF OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitSplitMergeLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_LotReplacementTicketLot',N'V') IS NULL
BEGIN
    SELECT 'MISSING_226_OBJECTS' AS CheckName;
    RETURN;
END;

-- 0. Critical PostHandlingUnit patch must use effective carton quantity and join the HU balance view.
DECLARE @PostHandlingUnitDefinition nvarchar(max);
SET @PostHandlingUnitDefinition=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
SELECT 'PostHandlingUnitEffectivePackedQty' AS CheckName,
       CASE WHEN @PostHandlingUnitDefinition IS NOT NULL
                 AND CHARINDEX(N'@PackedQty=b.EffectivePackedQty',@PostHandlingUnitDefinition)>0
                 AND CHARINDEX(N'vw_FVN_HandlingUnitWipBalance b',@PostHandlingUnitDefinition)>0
            THEN 'PASS' ELSE 'FAIL' END AS CheckStatus;

-- Candidate ordering must keep earlier LOTs ahead of later LOTs and apply PartialPriority only inside a LOT.
DECLARE @CandidateDefinition nvarchar(max);
SET @CandidateDefinition=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates'));
SELECT 'IssueCandidateLotFifoBeforePartialPriority' AS CheckName,
       CASE WHEN @CandidateDefinition IS NOT NULL
                 AND CHARINDEX(N'lotFifo.FifoAtUtc,b.LotNo,b.MaterialLotId,PartialPriority',@CandidateDefinition)>0
            THEN 'PASS' ELSE 'FAIL' END AS CheckStatus;

-- 1. Header source/target conservation. This result must be empty.
SELECT h.SplitMergeId,h.SiteCode,h.OperationType,h.Status,
       SUM(CASE WHEN l.LineRole='SOURCE' THEN l.Quantity ELSE 0 END) AS SourceQty,
       SUM(CASE WHEN l.LineRole='TARGET' THEN l.Quantity ELSE 0 END) AS TargetQty,
       SUM(CASE WHEN l.LineRole='SOURCE' THEN l.Quantity ELSE 0 END)
         - SUM(CASE WHEN l.LineRole='TARGET' THEN l.Quantity ELSE 0 END) AS DifferenceQty
FROM MES.FVN_HandlingUnitSplitMerge h
JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeId=h.SplitMergeId
WHERE h.Status='POSTED'
GROUP BY h.SplitMergeId,h.SiteCode,h.OperationType,h.Status
HAVING SUM(CASE WHEN l.LineRole='SOURCE' THEN l.Quantity ELSE 0 END)
    <> SUM(CASE WHEN l.LineRole='TARGET' THEN l.Quantity ELSE 0 END);

-- 2. Event rows must link to the exact immutable operation line and must not post stock transactions.
SELECT e.HandlingUnitMaterialEventId,e.EventType,e.HandlingUnitId,e.MaterialLotId,
       e.Quantity,e.InventoryTransactionId,e.SplitMergeLineId,h.SplitMergeId,h.OperationType,l.LineRole
FROM MES.FVN_HandlingUnitMaterialEvent e
LEFT JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeLineId=e.SplitMergeLineId
LEFT JOIN MES.FVN_HandlingUnitSplitMerge h ON h.SplitMergeId=l.SplitMergeId
WHERE e.EventType IN('SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN')
  AND (e.InventoryTransactionId IS NOT NULL OR e.SplitMergeLineId IS NULL OR h.Status<>'POSTED'
       OR l.HandlingUnitId<>e.HandlingUnitId OR l.MaterialLotId<>e.MaterialLotId OR l.Quantity<>e.Quantity);

-- 3. Carton quantity must never be negative. Source HUs consumed by merge must be VOID with zero effective qty.
SELECT HandlingUnitId,SiteCode,ContainerCode,QrPayload,HandlingUnitStatus,
       PackedQty,EffectivePackedQty,PartNotIssuedQty,WipRemainingQty,CartonMaterialState
FROM MES.vw_FVN_HandlingUnitWipBalance
WHERE EffectivePackedQty<0 OR PartNotIssuedQty<0 OR WipRemainingQty<0
   OR (HandlingUnitStatus='VOID' AND EffectivePackedQty<>0);

-- 4. Event type counts and split/merge operation totals.
SELECT EventType,COUNT_BIG(*) AS EventCount,SUM(Quantity) AS TotalQty
FROM MES.FVN_HandlingUnitMaterialEvent
WHERE EventType IN('SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN')
GROUP BY EventType
ORDER BY EventType;

SELECT OperationType,Status,COUNT_BIG(*) AS OperationCount
FROM MES.FVN_HandlingUnitSplitMerge
GROUP BY OperationType,Status
ORDER BY OperationType,Status;

-- 5. Ticket-level replacement sets (no N x M edges). EXACT means one side has one LOT;
--    TICKET_LEVEL_AMBIGUOUS means both sides have multiple LOTs.
WITH LotSets AS
(
    SELECT SiteCode,ReturnTicketId,PartNo,
           COUNT(DISTINCT CASE WHEN LinkRole='ORIGINAL' THEN MaterialLotId END) AS OriginalLotCount,
           COUNT(DISTINCT CASE WHEN LinkRole='REPLACEMENT' THEN MaterialLotId END) AS ReplacementLotCount,
           SUM(CASE WHEN LinkRole='ORIGINAL' THEN Quantity ELSE 0 END) AS ReturnedQty,
           SUM(CASE WHEN LinkRole='REPLACEMENT' THEN Quantity ELSE 0 END) AS ReplacementQty
    FROM MES.vw_FVN_LotReplacementTicketLot
    GROUP BY SiteCode,ReturnTicketId,PartNo
)
SELECT SiteCode,ReturnTicketId,PartNo,OriginalLotCount,ReplacementLotCount,
       CASE WHEN OriginalLotCount=1 OR ReplacementLotCount=1 THEN 'EXACT' ELSE 'TICKET_LEVEL_AMBIGUOUS' END AS Confidence,
       ReturnedQty,ReplacementQty
FROM LotSets
ORDER BY SiteCode,ReturnTicketId,PartNo;

-- 6. New customer-return lines containing comma-separated LOT values must be blocked by the guard.
SELECT OBJECT_ID(N'dbo.tr_FVN_PhieuTraHangCT_SingleLotGuard',N'TR') AS SingleLotGuardTriggerObjectId;
