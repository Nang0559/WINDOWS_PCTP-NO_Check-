/*
 Migration 232: automatic LOT combination for component issue + per-part FIFO switch.
   - usp_FVN_ComponentHU_ListIssueCandidates (226 body) returns two more columns:
       LotAvailableQty = available stock of the carton's LOT in PART, EnforceFifo = dbo.FVN_ItemFifoConfig (screen "Cấu hình FIFO").
   - usp_FVN_ComponentIssue_PostHandlingUnit: the FIFO guard is skipped only for a part explicitly configured EnforceFifo = 0.
     A part with no configuration row keeps enforcing FIFO, as before.
 No table and no stock data is changed. Not changed: warehouse voucher FIFO (196) and WIP consumption FIFO (186).
 Apply after 226. SQL Server 2016 compatible. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61300, 'Migration 232 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '226')
    THROW 61301, 'Migration 226 must be applied before 232.', 1;
IF OBJECT_ID(N'dbo.FVN_ItemFifoConfig', N'U') IS NULL
    THROW 61302, 'dbo.FVN_ItemFifoConfig (migration 020) is missing.', 1;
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

DECLARE @def nvarchar(max), @at int,
        @anchor nvarchar(200) = N'b.PartNo=@PartNo AND b.StockState=''AVAILABLE''',
        @switch nvarchar(300) = N' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=0)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF @def IS NULL THROW 61303, 'usp_FVN_ComponentIssue_PostHandlingUnit is missing.', 1;
IF CHARINDEX(N'FVN_ItemFifoConfig', @def) = 0
BEGIN
    IF (LEN(@def) - LEN(REPLACE(@def, @anchor, N''))) / LEN(@anchor) <> 1
        THROW 61304, 'PostHandlingUnit does not contain exactly one FIFO guard anchor.', 1;
    SET @def = REPLACE(@def, @anchor, @anchor + @switch);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61305, 'Cannot locate CREATE in PostHandlingUnit definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '232')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('232', N'Component issue: automatic LOT combination data and per-part FIFO switch');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '232';
GO
