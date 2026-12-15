/*
 OPT-IN back-fill for migration 224: create the SEALED carton of tems that were received BEFORE 224 (no MES.FVN_HandlingUnit with QrPayload = tem QR).
 Review the list first (@Apply = 0 is the default, nothing is written). Run on a copy, then on production with @Apply = 1.

 Safety rule: a tem is back-filled only when its whole LOT is still intact, i.e. the LOT's on-hand quantity (all locations/states) is >= the sum of
 ReceivedQty of ALL its tems. If part of the LOT was already issued/consumed by the old LOT-level flow, the per-tem split is unknown, so those tems are
 listed as NEEDS_REVIEW and are NOT written. PackedQty = ReceivedQty of the tem.
 Moving stock PART -> WIP does NOT lower on-hand, so a LOT that already has any MES.FVN_ComponentIssueLine row is also NEEDS_REVIEW
 (its per-tem PART/WIP split is unknown).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59892, 'Run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224') THROW 59893, 'Migration 224 is not applied.', 1;

DECLARE @Apply bit = 0;                       -- 1 = write
DECLARE @SiteCode nvarchar(30) = NULL;        -- NULL = every site

IF OBJECT_ID(N'tempdb..#Tem') IS NOT NULL DROP TABLE #Tem;
SELECT c.ComponentLotId, c.SiteCode, c.PartNo, c.LotNo, c.TemNo, c.QrPayload, c.MaterialLotId, c.ReceivedQty,
       CASE WHEN ISNULL(b.OnHand, 0) >= ISNULL(r.LotReceived, 0)
             AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentIssueLine il WHERE il.MaterialLotId = c.MaterialLotId)
            THEN 'READY' ELSE 'NEEDS_REVIEW' END AS BackfillState
  INTO #Tem
  FROM MES.FVN_ComponentLot c
  OUTER APPLY (SELECT SUM(x.ReceivedQty) AS LotReceived FROM MES.FVN_ComponentLot x
                WHERE x.MaterialLotId = c.MaterialLotId AND x.Status <> 'CANCELLED') r
  OUTER APPLY (SELECT SUM(ib.OnHandQty) AS OnHand FROM MES.FVN_InventoryBalance ib
                WHERE ib.SiteCode = c.SiteCode AND ib.PartNo = c.PartNo AND ib.MaterialLotId = c.MaterialLotId) b
 WHERE c.ReceivedQty > 0 AND c.ReceivedQty <= c.IssuedQty AND c.MaterialLotId IS NOT NULL AND c.Status IN ('RECEIVED','PARTIALLY_RECEIVED')
   AND (@SiteCode IS NULL OR c.SiteCode = @SiteCode)
   AND NOT EXISTS (SELECT 1 FROM MES.FVN_HandlingUnit h WHERE h.QrPayload = c.QrPayload);

SELECT BackfillState, COUNT(*) Tems, SUM(ReceivedQty) Qty FROM #Tem GROUP BY BackfillState;
SELECT * FROM #Tem ORDER BY BackfillState, SiteCode, PartNo, LotNo, TemNo;

IF @Apply = 1
BEGIN
    BEGIN TRANSACTION;
    DECLARE @Id bigint, @Q decimal(19,6);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT ComponentLotId, ReceivedQty FROM #Tem WHERE BackfillState = 'READY' ORDER BY ComponentLotId;
    OPEN cur; FETCH NEXT FROM cur INTO @Id, @Q;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit @ComponentLotId = @Id, @Actor = N'BACKFILL_300';
        FETCH NEXT FROM cur INTO @Id, @Q;
    END;
    CLOSE cur; DEALLOCATE cur;
    COMMIT TRANSACTION;
    PRINT 'Back-fill applied to READY tems.';
END
ELSE PRINT 'Preview only (@Apply = 0). Nothing was written.';
