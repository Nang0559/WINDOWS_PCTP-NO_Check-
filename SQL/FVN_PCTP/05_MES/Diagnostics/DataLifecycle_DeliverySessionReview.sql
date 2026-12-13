/*
 Data Lifecycle - delivery session review (Phase 2, part D).
 READ-ONLY diagnostic. No DDL, DML or cleanup. SQL Server 2016 / compatibility 130.

 Why: the 2026-12-12 profile found 49 sessions, 41 with ClosedAtUtc and 8 with NULL ClosedAtUtc, 448 session lines and 0 scan rows.
 A NULL ClosedAtUtc is NORMAL for OPEN / PREPARING sessions and is a DEFECT only for terminal sessions (CONFIRMED / CLOSED / CANCELLED).
 Status values come from CK_FVN_DeliverySession_Status: OPEN, PREPARING, CONFIRMED, CLOSED, CANCELLED.
 The script classifies each session for review. It does not change any session and does not decide archive eligibility
 (a session is archivable only as a whole aggregate, per MES_DATA_LIFECYCLE_ARCHITECTURE.md section 4).

 Parameter: @StaleDays = age (days since CreatedAtUtc) after which an OPEN/PREPARING session is reported as STALE_ACTIVE.
 Capture ALL result sets. Suggested: sqlcmd -W.
*/
SET NOCOUNT ON;
SET ANSI_WARNINGS OFF;
SET DEADLOCK_PRIORITY LOW;
SET LOCK_TIMEOUT 5000;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 63830, N'Delivery session review must run in FVN_PCTP.', 1;

DECLARE @StaleDays int = 3;
DECLARE @AsOfUtc datetime2(7) = SYSUTCDATETIME();
SELECT DB_NAME() AS DatabaseName, @AsOfUtc AS ProfiledAtUtc, @StaleDays AS StaleDays, N'READ_ONLY' AS ExecutionMode;

IF OBJECT_ID(N'MES.FVN_DeliverySession', N'U') IS NULL
BEGIN
    SELECT N'MES.FVN_DeliverySession not found.' AS DeliverySessionReview;
    RETURN;
END;

IF OBJECT_ID(N'tempdb..#S', N'U') IS NOT NULL DROP TABLE #S;

SELECT s.DeliverySessionId, s.SiteCode, s.CustomerNo, s.DeliveryMode, s.SessionDate, s.DeliveryHour,
       s.SessionStatus, s.CreatedAtUtc, s.ClosedAtUtc,
       DATEDIFF(day, s.CreatedAtUtc, @AsOfUtc) AS AgeDays,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliverySessionLine AS l WHERE l.DeliverySessionId = s.DeliverySessionId) AS LineCount,
       (SELECT COALESCE(SUM(l.RequiredQty), 0) FROM MES.FVN_DeliverySessionLine AS l WHERE l.DeliverySessionId = s.DeliverySessionId) AS RequiredQty,
       (SELECT COALESCE(SUM(l.AllocatedQty), 0) FROM MES.FVN_DeliverySessionLine AS l WHERE l.DeliverySessionId = s.DeliverySessionId) AS AllocatedQty,
       (SELECT COALESCE(SUM(l.ShippedQty), 0) FROM MES.FVN_DeliverySessionLine AS l WHERE l.DeliverySessionId = s.DeliverySessionId) AS ShippedQty,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryScan AS sc WHERE sc.DeliverySessionId = s.DeliverySessionId) AS ScanCount,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation AS a WHERE a.DeliverySessionId = s.DeliverySessionId AND a.AllocationStatus = 'ALLOCATED') AS OpenAllocations,
       (SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation AS a WHERE a.DeliverySessionId = s.DeliverySessionId AND a.AllocationStatus = 'POSTED') AS PostedAllocations
INTO #S
FROM MES.FVN_DeliverySession AS s;

-------------------------------------------------------------------------------
-- D1. Status x ClosedAtUtc presence
-------------------------------------------------------------------------------
SELECT SessionStatus,
       COUNT_BIG(*) AS Sessions,
       SUM(CASE WHEN ClosedAtUtc IS NULL THEN 1 ELSE 0 END) AS WithoutClosedAtUtc,
       SUM(CASE WHEN ClosedAtUtc IS NOT NULL THEN 1 ELSE 0 END) AS WithClosedAtUtc,
       MIN(CreatedAtUtc) AS FirstCreatedAtUtc, MAX(CreatedAtUtc) AS LastCreatedAtUtc
FROM #S
GROUP BY SessionStatus
ORDER BY SessionStatus;

-------------------------------------------------------------------------------
-- D2. Review class per session (each session once)
-------------------------------------------------------------------------------
SELECT x.ReviewClass, COUNT_BIG(*) AS Sessions,
       SUM(x.LineCount) AS Lines, SUM(x.ScanCount) AS Scans,
       SUM(x.OpenAllocations) AS OpenAllocations, SUM(x.PostedAllocations) AS PostedAllocations
FROM
(
    SELECT *,
           CASE
             WHEN SessionStatus IN ('OPEN','PREPARING') AND AgeDays <= @StaleDays         THEN 'ACTIVE'
             WHEN SessionStatus IN ('OPEN','PREPARING')                                    THEN 'STALE_ACTIVE'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED','CANCELLED') AND ClosedAtUtc IS NULL THEN 'TERMINAL_MISSING_CLOSED_AT'
             WHEN SessionStatus = 'CANCELLED' AND PostedAllocations > 0                    THEN 'CANCELLED_WITH_POSTED_ALLOCATION'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED') AND OpenAllocations > 0          THEN 'TERMINAL_WITH_OPEN_ALLOCATION'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED') AND PostedAllocations = 0 AND ScanCount = 0 THEN 'TERMINAL_NO_SCAN_NO_POSTING'
             ELSE 'TERMINAL_CONSISTENT' END AS ReviewClass
    FROM #S
) AS x
GROUP BY x.ReviewClass
ORDER BY CASE x.ReviewClass WHEN 'ACTIVE' THEN 1 WHEN 'STALE_ACTIVE' THEN 2 ELSE 3 END, x.ReviewClass;

-------------------------------------------------------------------------------
-- D3. Sessions that need a decision (everything except ACTIVE / TERMINAL_CONSISTENT)
-------------------------------------------------------------------------------
SELECT x.ReviewClass, x.DeliverySessionId, x.SiteCode, x.CustomerNo, x.DeliveryMode, x.SessionDate, x.DeliveryHour,
       x.SessionStatus, x.CreatedAtUtc, x.ClosedAtUtc, x.AgeDays,
       x.LineCount, x.RequiredQty, x.AllocatedQty, x.ShippedQty, x.ScanCount, x.OpenAllocations, x.PostedAllocations
FROM
(
    SELECT *,
           CASE
             WHEN SessionStatus IN ('OPEN','PREPARING') AND AgeDays <= @StaleDays         THEN 'ACTIVE'
             WHEN SessionStatus IN ('OPEN','PREPARING')                                    THEN 'STALE_ACTIVE'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED','CANCELLED') AND ClosedAtUtc IS NULL THEN 'TERMINAL_MISSING_CLOSED_AT'
             WHEN SessionStatus = 'CANCELLED' AND PostedAllocations > 0                    THEN 'CANCELLED_WITH_POSTED_ALLOCATION'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED') AND OpenAllocations > 0          THEN 'TERMINAL_WITH_OPEN_ALLOCATION'
             WHEN SessionStatus IN ('CONFIRMED','CLOSED') AND PostedAllocations = 0 AND ScanCount = 0 THEN 'TERMINAL_NO_SCAN_NO_POSTING'
             ELSE 'TERMINAL_CONSISTENT' END AS ReviewClass
    FROM #S
) AS x
WHERE x.ReviewClass NOT IN ('ACTIVE','TERMINAL_CONSISTENT')
ORDER BY x.ReviewClass, x.CreatedAtUtc DESC;

-------------------------------------------------------------------------------
-- D4. Line status distribution by session status (448 lines at profile time)
-------------------------------------------------------------------------------
SELECT s.SessionStatus, l.LineStatus, COUNT_BIG(*) AS Lines,
       SUM(l.RequiredQty) AS RequiredQty, SUM(l.AllocatedQty) AS AllocatedQty, SUM(l.ShippedQty) AS ShippedQty
FROM MES.FVN_DeliverySessionLine AS l
INNER JOIN MES.FVN_DeliverySession AS s ON s.DeliverySessionId = l.DeliverySessionId
GROUP BY s.SessionStatus, l.LineStatus
ORDER BY s.SessionStatus, l.LineStatus;

-------------------------------------------------------------------------------
-- D5. Child rows whose session header is missing (expected 0)
-------------------------------------------------------------------------------
SELECT N'DeliverySessionLine' AS ChildTable, COUNT_BIG(*) AS OrphanRows
FROM MES.FVN_DeliverySessionLine AS l
WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_DeliverySession AS s WHERE s.DeliverySessionId = l.DeliverySessionId)
UNION ALL
SELECT N'DeliveryScan', COUNT_BIG(*)
FROM MES.FVN_DeliveryScan AS sc
WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_DeliverySession AS s WHERE s.DeliverySessionId = sc.DeliverySessionId)
UNION ALL
SELECT N'DeliveryAllocation', COUNT_BIG(*)
FROM MES.FVN_DeliveryAllocation AS a
WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_DeliverySession AS s WHERE s.DeliverySessionId = a.DeliverySessionId);

SELECT N'READ_ONLY: no schema or business data was changed.' AS DeliverySessionReviewResult, @AsOfUtc AS ProfiledAtUtc;
GO
