/*
 Data Lifecycle - LOT status review (Phase 2, part C).
 READ-ONLY diagnostic. No DDL, DML or cleanup. SQL Server 2016 / compatibility 130.

 Why: the 2026-12-12 profile showed MES.FVN_MaterialLot = 635 rows, 622 BLOCKED and 13 AVAILABLE, with only 14 inventory balance rows.
 In this schema LotStatus='BLOCKED' is NOT necessarily a quality block: migration 032 registers a component LOT as BLOCKED when its PO tem
 is issued/printed (SourceReference 'COMPONENT_PO:<ComponentLotId>') and migrations 062/224/300 set it AVAILABLE on receipt.
 This script separates "registered, never received" from "BLOCKED with stock" and "BLOCKED with ledger history", so the lifecycle rules
 do not treat the whole BLOCKED population the same way.
 It does NOT decide archive eligibility. Capture ALL result sets. Suggested: sqlcmd -W.
*/
SET NOCOUNT ON;
SET ANSI_WARNINGS OFF;
SET DEADLOCK_PRIORITY LOW;
SET LOCK_TIMEOUT 5000;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 63820, N'LOT status review must run in FVN_PCTP.', 1;

DECLARE @AsOfUtc datetime2(7) = SYSUTCDATETIME();
SELECT DB_NAME() AS DatabaseName, @AsOfUtc AS ProfiledAtUtc, N'READ_ONLY' AS ExecutionMode;

IF OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL
BEGIN
    SELECT N'MES.FVN_MaterialLot not found.' AS LotStatusReview;
    RETURN;
END;

IF OBJECT_ID(N'tempdb..#Lot', N'U') IS NOT NULL DROP TABLE #Lot;

SELECT l.MaterialLotId, l.SiteCode, l.PartNo, l.LotNo, l.LotType, l.LotStatus,
       l.SourceSystem,
       CASE WHEN l.SourceReference IS NULL THEN N'(none)'
            WHEN CHARINDEX(N':', l.SourceReference) > 0 THEN LEFT(l.SourceReference, CHARINDEX(N':', l.SourceReference) - 1)
            ELSE N'(other)' END AS SourceKind,
       l.SourceReference,
       l.CreatedAtUtc,
       CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_InventoryBalance AS b
                                      WHERE b.MaterialLotId = l.MaterialLotId AND (b.OnHandQty <> 0 OR b.ReservedQty <> 0))
                         THEN 1 ELSE 0 END) AS HasBalance,
       CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_InventoryTransaction AS t
                                      WHERE t.MaterialLotId = l.MaterialLotId)
                         THEN 1 ELSE 0 END) AS HasLedger,
       CONVERT(bigint, NULL) AS ComponentLotId,
       CONVERT(varchar(20), NULL) AS ComponentStatus,
       CONVERT(decimal(18,3), NULL) AS ComponentIssuedQty,
       CONVERT(decimal(18,3), NULL) AS ComponentReceivedQty
INTO #Lot
FROM MES.FVN_MaterialLot AS l;

-- Component PO tem link (only when the table exists in this database).
IF OBJECT_ID(N'MES.FVN_ComponentLot', N'U') IS NOT NULL
BEGIN
    EXEC (N'
    UPDATE x
       SET x.ComponentLotId = c.ComponentLotId, x.ComponentStatus = c.Status,
           x.ComponentIssuedQty = c.IssuedQty, x.ComponentReceivedQty = c.ReceivedQty
      FROM #Lot AS x
      INNER JOIN MES.FVN_ComponentLot AS c
              ON c.ComponentLotId = TRY_CONVERT(bigint, SUBSTRING(x.SourceReference, 14, 30))
     WHERE x.SourceReference LIKE N''COMPONENT_PO:%'';');
END;

-------------------------------------------------------------------------------
-- C1. Status x type x source (what kind of LOT is each status made of)
-------------------------------------------------------------------------------
SELECT SiteCode, LotType, LotStatus, SourceSystem, SourceKind,
       COUNT_BIG(*) AS LotCount,
       SUM(CASE WHEN HasBalance = 1 THEN 1 ELSE 0 END) AS LotsWithBalance,
       SUM(CASE WHEN HasLedger = 1 THEN 1 ELSE 0 END) AS LotsWithLedger,
       MIN(CreatedAtUtc) AS FirstCreatedAtUtc, MAX(CreatedAtUtc) AS LastCreatedAtUtc
FROM #Lot
GROUP BY SiteCode, LotType, LotStatus, SourceSystem, SourceKind
ORDER BY SiteCode, LotType, LotStatus, SourceSystem, SourceKind;

-------------------------------------------------------------------------------
-- C2. Classification of every LOT (each LOT appears exactly once).
--     This is a REVIEW label, not an archive decision.
-------------------------------------------------------------------------------
SELECT x.LotClass, x.LotStatus, COUNT_BIG(*) AS LotCount,
       MIN(x.CreatedAtUtc) AS FirstCreatedAtUtc, MAX(x.CreatedAtUtc) AS LastCreatedAtUtc,
       SUM(CASE WHEN x.CreatedAtUtc >= DATEADD(day, -7, @AsOfUtc) THEN 1 ELSE 0 END) AS CreatedLast7Days,
       SUM(CASE WHEN x.CreatedAtUtc <  DATEADD(day, -30, @AsOfUtc) THEN 1 ELSE 0 END) AS OlderThan30Days
FROM
(
    SELECT *,
           CASE
             WHEN LotStatus = 'BLOCKED' AND HasBalance = 1                                   THEN 'BLOCKED_WITH_STOCK'
             WHEN LotStatus = 'BLOCKED' AND HasLedger = 1                                    THEN 'BLOCKED_LEDGER_NO_STOCK'
             WHEN LotStatus = 'BLOCKED' AND SourceKind = N'COMPONENT_PO'
                  AND ISNULL(ComponentReceivedQty, 0) = 0                                    THEN 'REGISTERED_NOT_RECEIVED'
             WHEN LotStatus = 'BLOCKED' AND SourceKind = N'COMPONENT_PO'                     THEN 'BLOCKED_PO_RECEIVED_QTY_BUT_NO_LEDGER'
             WHEN LotStatus = 'BLOCKED'                                                      THEN 'BLOCKED_OTHER'
             WHEN LotStatus IN ('AVAILABLE','RECEIVED') AND HasBalance = 1                   THEN 'ACTIVE_WITH_STOCK'
             WHEN LotStatus IN ('AVAILABLE','RECEIVED') AND HasLedger = 1                    THEN 'ACTIVE_STATUS_ZERO_STOCK'
             WHEN LotStatus IN ('AVAILABLE','RECEIVED')                                      THEN 'ACTIVE_STATUS_NO_ACTIVITY'
             WHEN LotStatus = 'QUARANTINE'                                                   THEN 'QUARANTINE'
             WHEN LotStatus IN ('CONSUMED','CLOSED')                                         THEN 'TERMINAL_STATUS'
             ELSE 'UNCLASSIFIED' END AS LotClass
    FROM #Lot
) AS x
GROUP BY x.LotClass, x.LotStatus
ORDER BY LotCount DESC, x.LotClass;

-------------------------------------------------------------------------------
-- C3. Inconsistencies that need a human decision (not data fixes).
-------------------------------------------------------------------------------
SELECT N'BLOCKED_WITH_STOCK' AS Finding, MaterialLotId, SiteCode, PartNo, LotNo, LotStatus, SourceReference, CreatedAtUtc
FROM #Lot WHERE LotStatus = 'BLOCKED' AND HasBalance = 1
UNION ALL
SELECT N'BLOCKED_PO_RECEIVED_QTY_BUT_NO_LEDGER', MaterialLotId, SiteCode, PartNo, LotNo, LotStatus, SourceReference, CreatedAtUtc
FROM #Lot WHERE LotStatus = 'BLOCKED' AND SourceKind = N'COMPONENT_PO' AND ISNULL(ComponentReceivedQty, 0) > 0 AND HasLedger = 0
UNION ALL
SELECT N'ACTIVE_STATUS_BUT_NEVER_IN_LEDGER', MaterialLotId, SiteCode, PartNo, LotNo, LotStatus, SourceReference, CreatedAtUtc
FROM #Lot WHERE LotStatus IN ('AVAILABLE','RECEIVED') AND HasLedger = 0 AND HasBalance = 0
ORDER BY Finding, CreatedAtUtc DESC;

-------------------------------------------------------------------------------
-- C4. Reference: stock states present in the balance table (a BLOCKED stock STATE is a different thing from LotStatus).
-------------------------------------------------------------------------------
SELECT SiteCode, StockState, COUNT_BIG(*) AS BalanceRows, COUNT(DISTINCT MaterialLotId) AS DistinctLots,
       SUM(OnHandQty) AS OnHandQty, SUM(ReservedQty) AS ReservedQty
FROM MES.FVN_InventoryBalance
GROUP BY SiteCode, StockState
ORDER BY SiteCode, StockState;

SELECT N'READ_ONLY: no schema or business data was changed.' AS LotStatusReviewResult, @AsOfUtc AS ProfiledAtUtc;
GO
