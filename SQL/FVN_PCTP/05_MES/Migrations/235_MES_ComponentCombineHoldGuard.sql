/*
 Migration 235: an OPEN manual combine tem (FVNG, 233) now really holds its cartons, at SQL level.
   1. Guard trigger MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold on MES.FVN_HandlingUnitMaterialEvent (AFTER INSERT):
      an ISSUE_TO_WIP or DIRECT_ISSUE event is refused (61644) when the carton's remaining PART quantity after the event would drop
      below the quantity held by OPEN combine tems. This covers EVERY posting path: the scan screen, the warehouse voucher direct issue (196)
      and any other caller of usp_FVN_ComponentIssue_PostHandlingUnit. The issue made FROM a combine tem is the only exception:
      the caller sets SESSION_CONTEXT 'FVN_COMBINE_QR' = FVNG|<id> on the same connection, and the hold of THAT combine is ignored
      (holds of any other OPEN combine still apply). Free quantity (carton - held) can still be issued directly.
   2. usp_FVN_ComponentHU_ListIssueCandidates (232 body, same rows and order) adds HeldByOpenCombineQty, PartFreeQty, OpenCombineNo, LotHeldQty
      and CanSplit = 0 for a carton that is held, so the automatic FIFO plan stops counting quantity that an FVNG tem already holds.
 No stock row is written. SQL Server 2016+ (SESSION_CONTEXT). Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61640, 'Migration 235 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '234')
    THROW 61641, 'Migration 234 must be applied before 235.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentLotCombine', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent', N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NULL
    THROW 61642, 'Combine tem tables (233) or the carton event / balance objects are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '235')
    THROW 61643, 'Migration 235 was already applied.', 1;
GO

/* ==================== 1. Hold guard on every carton issue event ==================== */
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold', N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold;
GO
CREATE TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold
ON MES.FVN_HandlingUnitMaterialEvent
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    -- cheap exit: no inserted carton is held by an OPEN combine tem
    IF NOT EXISTS (SELECT 1
                     FROM inserted i
                     JOIN MES.FVN_ComponentLotCombineLine y ON y.HandlingUnitId = i.HandlingUnitId
                     JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId = y.ComponentLotCombineId AND g.Status = 'OPEN'
                    WHERE i.EventType IN ('ISSUE_TO_WIP', 'DIRECT_ISSUE'))
        RETURN;

    -- the issue made from a combine tem names it; its own hold is released for this statement only
    DECLARE @CombineQr nvarchar(40) = CONVERT(nvarchar(40), SESSION_CONTEXT(N'FVN_COMBINE_QR'));

    IF EXISTS (SELECT 1
                 FROM (SELECT DISTINCT i.HandlingUnitId FROM inserted i WHERE i.EventType IN ('ISSUE_TO_WIP', 'DIRECT_ISSUE')) x
                 JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId = x.HandlingUnitId
                CROSS APPLY (SELECT ISNULL(SUM(y.Quantity), 0) AS HeldOther
                               FROM MES.FVN_ComponentLotCombineLine y
                               JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId = y.ComponentLotCombineId AND g.Status = 'OPEN'
                              WHERE y.HandlingUnitId = x.HandlingUnitId
                                AND (@CombineQr IS NULL OR g.QrPayload <> @CombineQr)) h
                WHERE h.HeldOther > 0 AND b.PartNotIssuedQty < h.HeldOther)
        THROW 61644, N'Thùng đang được giữ cho tem ghép LOT (FVNG) còn mở: chỉ xuất được phần chưa giữ. Hãy quét tem ghép để xuất, hoặc hủy tem ghép trước khi xuất lẻ.', 1;
END;
GO

/* ==================== 2. Candidates: held quantity per carton and per LOT ==================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_ListIssueCandidates;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_ListIssueCandidates
    @SiteCode nvarchar(30), @PartNo nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId,b.SiteCode,b.ContainerCode,b.QrPayload,b.PartNo,b.MaterialLotId,b.LotNo,
           b.EffectivePackedQty,b.PartNotIssuedQty,b.WipRemainingQty,b.CartonMaterialState,
           ISNULL(pack.StandardPackQty,b.EffectivePackedQty) AS StandardPackQty,
           CASE WHEN b.EffectivePackedQty < ISNULL(pack.StandardPackQty,b.EffectivePackedQty)
                     OR b.PartNotIssuedQty < b.EffectivePackedQty THEN 0 ELSE 1 END AS PartialPriority,
           CASE WHEN b.PartNotIssuedQty=b.EffectivePackedQty AND b.WipRemainingQty=0
                     AND b.IssuedToWipQty=0 AND b.OpeningWipQty=0 AND b.ConsumedQty=0
                     AND b.NgReturnedQty=0 AND b.DirectReturnedQty=0
                     AND ISNULL(hold.HeldQty,0)=0 THEN 1 ELSE 0 END AS CanSplit,
           lotFifo.FifoAtUtc AS FirstReceiptAtUtc,
           lotStock.LotAvailableQty,
           ISNULL(fc.EnforceFifo,1) AS EnforceFifo,
           ISNULL(hold.HeldQty,0) AS HeldByOpenCombineQty,
           b.PartNotIssuedQty-ISNULL(hold.HeldQty,0) AS PartFreeQty,
           hold.OpenCombineNo,
           ISNULL(lotHold.LotHeldQty,0) AS LotHeldQty
    FROM MES.vw_FVN_HandlingUnitWipBalance b
    OUTER APPLY
    (
        SELECT MAX(CONVERT(decimal(19,6),cl.IssuedQty)) AS StandardPackQty
        FROM MES.FVN_ComponentLot cl
        WHERE cl.SiteCode=b.SiteCode AND cl.PartNo=b.PartNo AND cl.MaterialLotId=b.MaterialLotId
    ) pack
    OUTER APPLY
    (
        SELECT TOP (1) f.FifoAtUtc
        FROM MES.vw_FVN_InventoryLotBalance f
        WHERE f.SiteCode=b.SiteCode AND f.PartNo=b.PartNo AND f.MaterialLotId=b.MaterialLotId
    ) lotFifo
    OUTER APPLY
    (
        SELECT SUM(ib.OnHandQty-ib.ReservedQty) AS LotAvailableQty
        FROM MES.FVN_InventoryBalance ib
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo
           AND la.AreaCount=1 AND la.AreaCode='PART'
        WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo AND ib.MaterialLotId=b.MaterialLotId
          AND ib.StockState='AVAILABLE' AND ib.OnHandQty>ib.ReservedQty
    ) lotStock
    OUTER APPLY
    (
        SELECT SUM(y.Quantity) AS HeldQty,
               STUFF((SELECT N', ' + g2.CombineNo
                        FROM MES.FVN_ComponentLotCombineLine y2
                        JOIN MES.FVN_ComponentLotCombine g2 ON g2.ComponentLotCombineId=y2.ComponentLotCombineId AND g2.Status='OPEN'
                       WHERE y2.HandlingUnitId=b.HandlingUnitId
                       ORDER BY g2.ComponentLotCombineId
                         FOR XML PATH(N''),TYPE).value('.','nvarchar(400)'),1,2,N'') AS OpenCombineNo
        FROM MES.FVN_ComponentLotCombineLine y
        JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status='OPEN'
        WHERE y.HandlingUnitId=b.HandlingUnitId
    ) hold
    OUTER APPLY
    (
        SELECT SUM(y.Quantity) AS LotHeldQty
        FROM MES.FVN_ComponentLotCombineLine y
        JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status='OPEN'
        WHERE g.SiteCode=b.SiteCode AND y.MaterialLotId=b.MaterialLotId
    ) lotHold
    LEFT JOIN dbo.FVN_ItemFifoConfig fc ON fc.SiteCode=b.SiteCode AND fc.PartNo=b.PartNo
    WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo
      AND b.HandlingUnitStatus='SEALED' AND b.PartNotIssuedQty>0
      AND EXISTS
      (
          SELECT 1
          FROM MES.FVN_InventoryBalance ib
          JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo
             AND la.AreaCount=1 AND la.AreaCode='PART'
          WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo AND ib.MaterialLotId=b.MaterialLotId
            AND ib.StockState='AVAILABLE' AND ib.OnHandQty>ib.ReservedQty
      )
    -- First establish LOT FIFO; only within the same LOT prefer partial cartons, then intact cartons.
    ORDER BY CASE WHEN lotFifo.FifoAtUtc IS NULL THEN 1 ELSE 0 END,
             lotFifo.FifoAtUtc,b.LotNo,b.MaterialLotId,PartialPriority,b.PartNotIssuedQty,b.HandlingUnitId;
END;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_ListIssueCandidates TO MES_Operator;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '235')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('235', N'Component combine tem hold guard (SQL trigger) and held quantity in FIFO candidates');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '235';
GO
