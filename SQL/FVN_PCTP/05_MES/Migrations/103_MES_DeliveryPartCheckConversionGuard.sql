/*
 Migration 103: FCC tem check refuses a variant whose unit conversion is not confirmed.

 Why: 098 answers MATCH as soon as the factory part on the FCC tem is ONE of the factory parts reachable from the customer part.
 With variants (102) a candidate can still need a unit conversion (QtyConversion REQUIRED / UNKNOWN). The delivery screens already
 refuse such a part when they compute shortage (IsUsable = false), but the tem scan would accept it and stock would be deducted
 without a conversion. Safety rule: never deduct when the unit conversion is not confirmed.

 MES.fn_FVN_DeliveryPartCheck keeps its signature and its three existing statuses and gains:
   CheckStatus = 'MATCH_CONVERSION'  the tem part IS a candidate, but its conversion is REQUIRED or UNKNOWN -> caller must reject
   MatchedStockPartNo                the candidate Inventory Part that matched the tem (exact IFS spelling), NULL unless MATCH / MATCH_CONVERSION
   MatchedQtyConversion              NONE / REQUIRED / UNKNOWN of that candidate, NULL when there is no match
 Application: DocQRRepository.CheckDeliveryPartWithIfs treats MATCH_CONVERSION as a rejection (same as MISMATCH).

 Read only. Apply after 102 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+.
 Rollback: re-run 098 (restores the previous function body); DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '103';
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55440, 'Migration 103 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '102')
    THROW 55441, 'Migration 102 must be applied before 103.', 1;
GO

IF OBJECT_ID(N'MES.fn_FVN_DeliveryPartCheck', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_DeliveryPartCheck;
GO
CREATE FUNCTION MES.fn_FVN_DeliveryPartCheck
(
    @SiteCode       nvarchar(30),
    @CustomerNo     nvarchar(30),
    @CustomerPartNo nvarchar(100),
    @FactoryPartNo  nvarchar(100)
)
RETURNS TABLE
AS
RETURN
(
    WITH c AS
    (
        SELECT sp.InventoryPartNo,
               UPPER(REPLACE(REPLACE(LTRIM(RTRIM(sp.InventoryPartNo)), N'-', N''), N' ', N'')) AS NormInventoryPart,
               CASE WHEN (x.ConvFactor IS NOT NULL AND ABS(x.ConvFactor - 1) > 0.0000001)
                      OR (sp.ConvFactor IS NOT NULL AND sp.InvertedConvFactor IS NOT NULL AND sp.InvertedConvFactor <> 0
                          AND ABS(sp.ConvFactor / sp.InvertedConvFactor - 1) > 0.0000001) THEN 1 ELSE 0 END AS ConvRequired,
               CASE WHEN sp.ConvFactor IS NULL OR sp.InvertedConvFactor IS NULL OR sp.InvertedConvFactor = 0 THEN 1 ELSE 0 END AS ConvUnknown
        FROM IFS.FVN_SalesPartCrossReference AS x
        JOIN IFS.FVN_SalesPart AS sp
          ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
        WHERE x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo AND x.IsPresentInIfs = 1
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N''))
            = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    ),
    m AS   /* candidates that equal the tem part; one factory part may sit behind several Sales Parts: any row needing conversion taints it */
    (
        SELECT MIN(c.InventoryPartNo) AS InventoryPartNo,
               CASE WHEN SUM(c.ConvRequired) > 0 THEN 'REQUIRED' WHEN SUM(c.ConvUnknown) > 0 THEN 'UNKNOWN' ELSE 'NONE' END AS QtyConversion
        FROM c
        WHERE c.NormInventoryPart = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
    )
    SELECT CASE WHEN (SELECT COUNT(*) FROM c) = 0 THEN 'NOT_FOUND'
                WHEN (SELECT InventoryPartNo FROM m) IS NULL THEN 'MISMATCH'
                WHEN (SELECT QtyConversion FROM m) = 'NONE' THEN 'MATCH'
                ELSE 'MATCH_CONVERSION' END AS CheckStatus,
           (SELECT COUNT(*) FROM c) AS CandidateCount,
           (SELECT InventoryPartNo FROM m) AS MatchedStockPartNo,
           (SELECT QtyConversion FROM m) AS MatchedQtyConversion
);
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '103')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('103', N'Delivery part check refuses a variant whose unit conversion is not confirmed (MATCH_CONVERSION)');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '103';
GO
