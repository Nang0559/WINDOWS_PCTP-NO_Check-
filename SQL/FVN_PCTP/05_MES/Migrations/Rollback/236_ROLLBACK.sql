/* Rollback 236: back to the 232 / 196 behaviour (parts without a FIFO configuration row are enforced again). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61660, 'Rollback 236 may run only in FVN_PCTP.', 1;
GO
DECLARE @def nvarchar(max), @at int,
        @new nvarchar(400) = N' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=0)',
        @old nvarchar(400) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF (LEN(@def) - LEN(REPLACE(@def, @old, N''))) / LEN(@old) = 1
BEGIN
    SET @def = REPLACE(@def, @old, @new);
    SET @def = STUFF(@def, CHARINDEX(N'CREATE', @def), 6, N'ALTER');
    EXEC(@def);
END;
GO
DECLARE @def nvarchar(max),
        @switch nvarchar(300) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton'));
IF (LEN(@def) - LEN(REPLACE(@def, @switch, N''))) / LEN(@switch) = 1
BEGIN
    SET @def = REPLACE(@def, @switch, N'');
    SET @def = STUFF(@def, CHARINDEX(N'CREATE', @def), 6, N'ALTER');
    EXEC(@def);
END;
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
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '236';
GO
