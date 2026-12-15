/* Rollback 235: removes the hold trigger and restores the 232 body of usp_FVN_ComponentHU_ListIssueCandidates. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61650, 'Rollback 235 may run only in FVN_PCTP.', 1;
GO
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold', N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold;
GO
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
                     AND b.NgReturnedQty=0 AND b.DirectReturnedQty=0 THEN 1 ELSE 0 END AS CanSplit,
           lotFifo.FifoAtUtc AS FirstReceiptAtUtc,
           lotStock.LotAvailableQty,
           ISNULL(fc.EnforceFifo,1) AS EnforceFifo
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
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '235';
GO
