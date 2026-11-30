/*
 Migration 104: IFS-only delivery label validation and retirement of manual ComparePart.

 Apply after 103 in FVN_PCTP.
 - Sales Part / Cross Reference is the authoritative customer -> factory part map.
 - If no Cross Reference exists, direct Inventory Part is accepted only when the customer code itself is a real IFS Inventory Part.
 - Every other result is NOT_FOUND / MISMATCH / MATCH_CONVERSION and the scan must not pass.
 - Remove the ComparePart reconciliation view and archive the legacy mapping table without deleting its rows.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 55450, 'Migration 104 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '103')
    THROW 55451, 'Migration 103 must be applied before 104.', 1;
GO

IF OBJECT_ID(N'MES.vw_FVN_ComparePartReconcile', N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ComparePartReconcile;
GO

IF OBJECT_ID(N'dbo.tbl_QR_ComparePart', N'U') IS NOT NULL
BEGIN
    IF OBJECT_ID(N'dbo.FVN_Archive_QR_ComparePart', N'U') IS NOT NULL
        THROW 55452, 'Both active and archive ComparePart tables exist. Resolve manually; migration will not overwrite archive.', 1;
    EXEC sys.sp_rename N'dbo.tbl_QR_ComparePart', N'FVN_Archive_QR_ComparePart';
END;
GO

IF OBJECT_ID(N'MES.fn_FVN_DeliveryPartCheck', N'IF') IS NOT NULL
    DROP FUNCTION MES.fn_FVN_DeliveryPartCheck;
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
    m AS
    (
        SELECT MIN(c.InventoryPartNo) AS InventoryPartNo,
               CASE WHEN SUM(c.ConvRequired) > 0 THEN 'REQUIRED'
                    WHEN SUM(c.ConvUnknown) > 0 THEN 'UNKNOWN' ELSE 'NONE' END AS QtyConversion
        FROM c
        WHERE c.NormInventoryPart = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
    ),
    refCount AS
    (
        SELECT COUNT(*) AS N
        FROM IFS.FVN_SalesPartCrossReference AS x
        WHERE x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo AND x.IsPresentInIfs = 1
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N''))
            = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    ),
    directPart AS
    (
        SELECT MIN(ip.PartNo) AS PartNo, COUNT(*) AS N
        FROM IFS.FVN_InventoryPart AS ip
        WHERE ip.SiteCode = @SiteCode
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ip.PartNo)), N'-', N''), N' ', N''))
            = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    )
    SELECT CASE
             WHEN (SELECT COUNT(*) FROM c) = 0 AND (SELECT N FROM refCount) = 0 AND (SELECT N FROM directPart) = 1
               THEN CASE WHEN UPPER(REPLACE(REPLACE(LTRIM(RTRIM((SELECT PartNo FROM directPart))), N'-', N''), N' ', N''))
                              = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
                         THEN 'MATCH' ELSE 'MISMATCH' END
             WHEN (SELECT COUNT(*) FROM c) = 0 THEN 'NOT_FOUND'
             WHEN (SELECT InventoryPartNo FROM m) IS NULL THEN 'MISMATCH'
             WHEN (SELECT QtyConversion FROM m) = 'NONE' THEN 'MATCH'
             ELSE 'MATCH_CONVERSION'
           END AS CheckStatus,
           (SELECT COUNT(*) FROM c) AS CandidateCount,
           (SELECT InventoryPartNo FROM m) AS MatchedStockPartNo,
           (SELECT QtyConversion FROM m) AS MatchedQtyConversion
);
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '104')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('104', N'IFS-only delivery part validation; archive manual ComparePart');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '104';
GO
