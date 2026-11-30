/*
 Migration 102: one customer part -> SEVERAL factory parts (variants of one finished good that differ only in the components inside).

 Facts (factory, confirmed): every variant is its own Sales Part in IFS, all reachable from the same customer part through the Cross
 Reference. So IFS already holds the mapping; nothing is stored in PCTP. Migration 101 returned AMBIGUOUS for such a code and the delivery
 screens stopped; this migration only adds the read side that lists the variants.

 Rules the application builds on top of these objects:
   - one delivery line = exactly ONE factory part (variants are never mixed on a line);
   - FIFO is applied inside the chosen factory part only; there is no priority between variants;
   - the factory part on the FCC tem decides the variant (MES.fn_FVN_DeliveryPartCheck, migration 098, already tests "tem part is one of the candidates");
   - stock, Slot and LOT stay keyed by the factory part.

 1. MES.fn_FVN_StockPartCandidates(@SiteCode, @CustomerNo, @CustomerPartNo)
      one row per distinct existing Inventory Part reachable from the customer part: StockPartNo, CatalogNo (MIN, with CatalogCount),
      SourceKind (CROSS_REF / DIRECT_INVENTORY), QtyConversion (NONE / REQUIRED / UNKNOWN, same test as 101). No row = nothing to ship.
      @CustomerNo NULL/blank = every customer (same as 101). Never TOP 1.
 2. MES.vw_FVN_StockPartVariants
      one row per (Site, Customer, customer part, factory part) for customer parts with MORE than one factory part, with stock on hand.
      Review it after each IFS sync: these are the codes the delivery screens now treat as "choose by tem / by FIFO of the variant".

 Read only. Apply after 101 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+.
 Rollback: DROP VIEW MES.vw_FVN_StockPartVariants; DROP FUNCTION MES.fn_FVN_StockPartCandidates; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '102';
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55430, 'Migration 102 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '101')
    THROW 55431, 'Migration 101 must be applied before 102.', 1;
GO

IF OBJECT_ID(N'MES.vw_FVN_StockPartVariants', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_StockPartVariants;
GO
IF OBJECT_ID(N'MES.fn_FVN_StockPartCandidates', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_StockPartCandidates;
GO
CREATE FUNCTION MES.fn_FVN_StockPartCandidates
(
    @SiteCode       nvarchar(30),
    @CustomerNo     nvarchar(30),
    @CustomerPartNo nvarchar(100)
)
RETURNS TABLE
AS
RETURN
(
    WITH x AS
    (
        SELECT sp.CatalogNo, ip.PartNo AS StockPartNo,
               CASE WHEN (xr.ConvFactor IS NOT NULL AND ABS(xr.ConvFactor - 1) > 0.0000001)
                      OR (sp.ConvFactor IS NOT NULL AND sp.InvertedConvFactor IS NOT NULL AND sp.InvertedConvFactor <> 0
                          AND ABS(sp.ConvFactor / sp.InvertedConvFactor - 1) > 0.0000001) THEN 1 ELSE 0 END AS ConvRequired,
               CASE WHEN sp.ConvFactor IS NULL OR sp.InvertedConvFactor IS NULL OR sp.InvertedConvFactor = 0 THEN 1 ELSE 0 END AS ConvUnknown
        FROM IFS.FVN_SalesPartCrossReference AS xr
        JOIN IFS.FVN_SalesPart AS sp
          ON sp.SiteCode = xr.SiteCode AND sp.CatalogNo = xr.CatalogNo AND sp.IsPresentInIfs = 1
        JOIN IFS.FVN_InventoryPart AS ip
          ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
        WHERE xr.SiteCode = @SiteCode AND xr.IsPresentInIfs = 1
          AND (NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NULL OR xr.CustomerNo = LTRIM(RTRIM(@CustomerNo)))
          AND LTRIM(RTRIM(xr.CustomerPartNo)) = LTRIM(RTRIM(@CustomerPartNo))
    ),
    refs AS (SELECT COUNT(*) AS RefRows FROM IFS.FVN_SalesPartCrossReference AS xr
             WHERE xr.SiteCode = @SiteCode AND xr.IsPresentInIfs = 1
               AND (NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NULL OR xr.CustomerNo = LTRIM(RTRIM(@CustomerNo)))
               AND LTRIM(RTRIM(xr.CustomerPartNo)) = LTRIM(RTRIM(@CustomerPartNo)))
    SELECT x.StockPartNo, MIN(x.CatalogNo) AS CatalogNo, COUNT(DISTINCT x.CatalogNo) AS CatalogCount,
           CONVERT(varchar(20), 'CROSS_REF') AS SourceKind,
           CASE WHEN SUM(x.ConvRequired) > 0 THEN 'REQUIRED' WHEN SUM(x.ConvUnknown) > 0 THEN 'UNKNOWN' ELSE 'NONE' END AS QtyConversion
    FROM x GROUP BY x.StockPartNo
    UNION ALL
    /* the customer code is a factory code itself: only when IFS has no Cross Reference at all for it (same rule as 101) */
    SELECT ip.PartNo, CONVERT(nvarchar(100), NULL), 0, CONVERT(varchar(20), 'DIRECT_INVENTORY'), 'NONE'
    FROM IFS.FVN_InventoryPart AS ip CROSS JOIN refs
    WHERE refs.RefRows = 0 AND ip.SiteCode = @SiteCode AND LTRIM(RTRIM(ip.PartNo)) = LTRIM(RTRIM(@CustomerPartNo))
);
GO

CREATE VIEW MES.vw_FVN_StockPartVariants
AS
/* Customer parts that reach more than one factory part (variants). OnHand = vFVN_STOCKTP.SLCONLAI of that factory part in the Site. */
WITH pairs AS
(
    SELECT DISTINCT xr.SiteCode, xr.CustomerNo, LTRIM(RTRIM(xr.CustomerPartNo)) AS CustomerPartNo
    FROM IFS.FVN_SalesPartCrossReference AS xr WHERE xr.IsPresentInIfs = 1 AND NULLIF(LTRIM(RTRIM(xr.CustomerPartNo)), N'') IS NOT NULL
),
c AS
(
    SELECT p.SiteCode, p.CustomerNo, p.CustomerPartNo, k.StockPartNo, k.CatalogNo, k.CatalogCount, k.QtyConversion,
           COUNT(*) OVER (PARTITION BY p.SiteCode, p.CustomerNo, p.CustomerPartNo) AS VariantCount
    FROM pairs AS p
    CROSS APPLY MES.fn_FVN_StockPartCandidates(p.SiteCode, p.CustomerNo, p.CustomerPartNo) AS k
)
SELECT c.SiteCode, c.CustomerNo, c.CustomerPartNo, c.StockPartNo, c.CatalogNo, c.VariantCount, c.QtyConversion,
       ISNULL((SELECT SUM(ISNULL(s.SLCONLAI, 0)) FROM dbo.vFVN_STOCKTP AS s WHERE s.SiteCode = c.SiteCode AND s.PART = c.StockPartNo), 0) AS OnHand
FROM c WHERE c.VariantCount > 1;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '102')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('102', N'Stock part candidates of a customer part (variants: one Sales Part per variant in IFS)');
GO
SELECT SiteCode, COUNT(DISTINCT CustomerPartNo) AS CustomerPartsWithVariants FROM MES.vw_FVN_StockPartVariants GROUP BY SiteCode;
GO
