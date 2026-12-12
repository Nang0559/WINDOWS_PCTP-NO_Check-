/*
 Migration 236: FIFO is enforced when issuing components ONLY for parts configured with EnforceFifo = 1 (screen "Cấu hình FIFO"),
 the same rule the finished-goods delivery uses (dbo.FVN_ItemFifoConfig). A part without a configuration row is no longer forced.
   1. usp_FVN_ComponentIssue_PostHandlingUnit: the FIFO guard (58618) now runs only for EnforceFifo = 1
      (232 skipped it only for EnforceFifo = 0, i.e. an unconfigured part was still enforced).
   2. usp_FVN_WhVoucher_PostCarton (196, direct warehouse issue): the same switch in front of its FIFO guard (61165).
   3. usp_FVN_ComponentHU_ListIssueCandidates: EnforceFifo = ISNULL(config, 0). Rows and order are unchanged: the candidate list is always
      in FIFO order because the AUTOMATIC LOT COMBINE (planner) follows FIFO for every part, configured or not, exactly like the delivery auto merge.
 Text patches are exact single-occurrence replacements on OBJECT_DEFINITION; if the expected text is not found exactly once the migration
 stops (6165x) instead of guessing. Stock is never written. Apply after 235. SQL Server 2016 compatible. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61650, 'Migration 236 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '235')
    THROW 61651, 'Migration 235 must be applied before 236.', 1;
IF OBJECT_ID(N'dbo.FVN_ItemFifoConfig', N'U') IS NULL THROW 61652, 'dbo.FVN_ItemFifoConfig (migration 020) is missing.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton', N'P') IS NULL
    THROW 61653, 'usp_FVN_ComponentIssue_PostHandlingUnit / usp_FVN_WhVoucher_PostCarton are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '236')
    THROW 61654, 'Migration 236 was already applied.', 1;
GO

/* ==================== 1. Issue by carton (PART -> WIP): FIFO only for configured parts ==================== */
DECLARE @def nvarchar(max), @at int,
        @old nvarchar(400) = N' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=0)',
        @new nvarchar(400) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF CHARINDEX(@new, @def) = 0
BEGIN
    IF (LEN(@def) - LEN(REPLACE(@def, @old, N''))) / LEN(@old) <> 1
        THROW 61655, 'PostHandlingUnit does not contain exactly one 232 FIFO switch (apply 232 first).', 1;
    SET @def = REPLACE(@def, @old, @new);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61656, 'Cannot locate CREATE in PostHandlingUnit definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO

/* ==================== 2. Direct warehouse issue (196): same switch ==================== */
DECLARE @def nvarchar(max), @at int,
        @anchor nvarchar(300) = N'WHERE b.SiteCode = @Site AND b.PartNo = @PartNo AND b.StockState = ''AVAILABLE'' AND b.OnHandQty > b.ReservedQty',
        @switch nvarchar(300) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton'));
IF CHARINDEX(N'FVN_ItemFifoConfig', @def) = 0
BEGIN
    IF (LEN(@def) - LEN(REPLACE(@def, @anchor, N''))) / LEN(@anchor) <> 1
        THROW 61657, 'usp_FVN_WhVoucher_PostCarton does not contain exactly one FIFO guard anchor.', 1;
    SET @def = REPLACE(@def, @anchor, @anchor + @switch);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61658, 'Cannot locate CREATE in usp_FVN_WhVoucher_PostCarton definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO

/* ==================== 3. Candidates: EnforceFifo = configured value, default 0 ==================== */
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
           ISNULL(fc.EnforceFifo,0) AS EnforceFifo,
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

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '236')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('236', N'Component issue FIFO only for parts configured EnforceFifo = 1');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '236';
GO
