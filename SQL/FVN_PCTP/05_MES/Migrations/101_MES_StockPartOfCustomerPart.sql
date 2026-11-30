/*
 Migration 101: ONE place that turns a CUSTOMER part code into the code the FACTORY stocks, for delivery.

 Three code layers (IFS):
   Factory   Inventory Part (PART_NO)      stock, LOT, Slot, MES, FCC production label   (dbo.FVN_STOCKTP.PART has the FK)
   Sales     Sales Part (CATALOG_NO)       sold code, unit of measure / conversion factors
   Customer  CUSTOMER_PART_NO              customer order, customer label (HVN), delivery document (MAHANG)
 Delivery must look stock up by the FACTORY code, show and print the CUSTOMER code. Chain (097):
   (Site, Customer, CustomerPartNo) -> Cross Reference -> Sales Part -> Inventory Part

 1. MES.fn_FVN_StockPartOfCustomerPart(@SiteCode, @CustomerNo, @CustomerPartNo)   one row, never TOP 1
      ResolveStatus  UNIQUE                   exactly one factory part
                     AMBIGUOUS                the code reaches several different factory parts   -> caller stops
                     INVENTORY_PART_MISSING   cross reference exists but its Inventory Part is not in IFS.FVN_InventoryPart -> caller stops
                     NOT_FOUND                no cross reference and the code is not an Inventory Part            -> caller stops
      SourceKind     CROSS_REF                resolved through the Cross Reference
                     DIRECT_INVENTORY         NO cross reference, and the customer code is itself an Inventory Part of the Site
                                              (the legacy "same code" case; same value as dbo.FVN_LUUPHIEUGIAOHANG.PartSource)
      StockPartNo    factory code (only when UNIQUE)         CatalogNo  sales code (only when exactly one)
      QtyConversion  REQUIRED  a unit factor differs from 1 (stock quantity != delivered quantity) -> caller stops, no silent guess
                     UNKNOWN   factors not synced / zero (treated like today: no conversion, but reported)
                     NONE      all factors are 1, or DIRECT_INVENTORY
      @CustomerNo NULL/empty = any customer (several customers mapping the code to different factory parts => AMBIGUOUS).
      Codes are compared trimmed and exact (order and cross reference both come from IFS).
 2. MES.vw_FVN_StockPartCoverage   every customer code (active cross references + delivered MAHANG without one) with its resolution.
      CoverageStatus: OK / SAME_CODE (customer code = factory code, informational) / AMBIGUOUS / INVENTORY_PART_MISSING /
                      NOT_FOUND / NEEDS_CONVERSION / UNIT_FACTORS_UNKNOWN.  Read it before and after IFS changes.

 Read only; nothing is written. Apply after 097 and 100 in FVN_PCTP. SQL Server 2016 RTM compatible (no CREATE OR ALTER, no TRIM). Re-runnable.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG', N'U') IS NULL
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '100')
BEGIN
    RAISERROR(N'Migration 101 must run in FVN_PCTP after migrations 097 and 100. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

IF OBJECT_ID(N'MES.vw_FVN_StockPartCoverage', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_StockPartCoverage;
GO
IF OBJECT_ID(N'MES.fn_FVN_StockPartOfCustomerPart', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_StockPartOfCustomerPart;
GO
CREATE FUNCTION MES.fn_FVN_StockPartOfCustomerPart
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
        SELECT sp.CatalogNo, sp.InventoryPartNo, ip.PartNo AS ExistingInventoryPart,
               CASE WHEN ip.PartNo IS NULL THEN 0
                    WHEN (xr.ConvFactor IS NOT NULL AND ABS(xr.ConvFactor - 1) > 0.0000001)
                      OR (sp.ConvFactor IS NOT NULL AND sp.InvertedConvFactor IS NOT NULL AND sp.InvertedConvFactor <> 0
                          AND ABS(sp.ConvFactor / sp.InvertedConvFactor - 1) > 0.0000001) THEN 1 ELSE 0 END AS ConvRequired,
               CASE WHEN ip.PartNo IS NULL THEN 0
                    WHEN sp.ConvFactor IS NULL OR sp.InvertedConvFactor IS NULL OR sp.InvertedConvFactor = 0 THEN 1 ELSE 0 END AS ConvUnknown
        FROM IFS.FVN_SalesPartCrossReference AS xr
        JOIN IFS.FVN_SalesPart AS sp
          ON sp.SiteCode = xr.SiteCode AND sp.CatalogNo = xr.CatalogNo AND sp.IsPresentInIfs = 1
        LEFT JOIN IFS.FVN_InventoryPart AS ip
          ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
        WHERE xr.SiteCode = @SiteCode AND xr.IsPresentInIfs = 1
          AND (NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NULL OR xr.CustomerNo = LTRIM(RTRIM(@CustomerNo)))
          AND LTRIM(RTRIM(xr.CustomerPartNo)) = LTRIM(RTRIM(@CustomerPartNo))
    ),
    a AS (SELECT COUNT(*) AS RefRows FROM x),
    s AS
    (
        SELECT COUNT(DISTINCT ExistingInventoryPart) AS FactoryParts, COUNT(DISTINCT CatalogNo) AS CatalogCount,
               MIN(ExistingInventoryPart) AS OnlyFactoryPart, MIN(CatalogNo) AS OnlyCatalog,
               ISNULL(SUM(ConvRequired), 0) AS ConvRequired, ISNULL(SUM(ConvUnknown), 0) AS ConvUnknown
        FROM x WHERE ExistingInventoryPart IS NOT NULL
    ),
    d AS
    (
        SELECT MIN(PartNo) AS PartNo
        FROM IFS.FVN_InventoryPart
        WHERE SiteCode = @SiteCode AND LTRIM(RTRIM(PartNo)) = LTRIM(RTRIM(@CustomerPartNo))
    )
    SELECT  CASE WHEN a.RefRows > 0 THEN CASE WHEN s.FactoryParts = 1 THEN 'UNIQUE'
                                              WHEN s.FactoryParts > 1 THEN 'AMBIGUOUS'
                                              ELSE 'INVENTORY_PART_MISSING' END
                 WHEN d.PartNo IS NOT NULL THEN 'UNIQUE'
                 ELSE 'NOT_FOUND' END AS ResolveStatus,
            CASE WHEN a.RefRows > 0 THEN 'CROSS_REF'
                 WHEN d.PartNo IS NOT NULL THEN 'DIRECT_INVENTORY'
                 ELSE CONVERT(varchar(20), NULL) END AS SourceKind,
            CASE WHEN a.RefRows > 0 THEN CASE WHEN s.FactoryParts = 1 THEN s.OnlyFactoryPart ELSE CONVERT(nvarchar(100), NULL) END
                 ELSE d.PartNo END AS StockPartNo,
            CASE WHEN a.RefRows > 0 AND s.CatalogCount = 1 THEN s.OnlyCatalog ELSE CONVERT(nvarchar(100), NULL) END AS CatalogNo,
            s.FactoryParts AS CandidateCount,
            CASE WHEN a.RefRows > 0 AND s.FactoryParts = 1
                 THEN CASE WHEN s.ConvRequired > 0 THEN 'REQUIRED' WHEN s.ConvUnknown > 0 THEN 'UNKNOWN' ELSE 'NONE' END
                 ELSE 'NONE' END AS QtyConversion
    FROM a CROSS JOIN s CROSS JOIN d
);
GO

CREATE VIEW MES.vw_FVN_StockPartCoverage
AS
/* One row per (Site, Customer, customer code). Delivered MAHANG that has no cross reference is listed with CustomerNo = its CustomerCode (may be NULL). */
SELECT k.SiteCode, k.CustomerNo, k.CustomerPartNo, k.CodeOrigin,
       r.ResolveStatus, r.SourceKind, r.StockPartNo, r.CatalogNo, r.CandidateCount, r.QtyConversion,
       CONVERT(bit, CASE WHEN r.StockPartNo IS NOT NULL AND r.StockPartNo = k.CustomerPartNo THEN 1 ELSE 0 END) AS SameCodeAsInventory,
       CASE WHEN r.ResolveStatus <> 'UNIQUE' THEN r.ResolveStatus
            WHEN r.QtyConversion = 'REQUIRED' THEN 'NEEDS_CONVERSION'
            WHEN r.QtyConversion = 'UNKNOWN' THEN 'UNIT_FACTORS_UNKNOWN'
            WHEN r.StockPartNo = k.CustomerPartNo THEN 'SAME_CODE'
            ELSE 'OK' END AS CoverageStatus
FROM
(
    SELECT SiteCode, CustomerNo, LTRIM(RTRIM(CustomerPartNo)) AS CustomerPartNo, CONVERT(varchar(12), 'CROSS_REF') AS CodeOrigin
    FROM IFS.FVN_SalesPartCrossReference
    WHERE IsPresentInIfs = 1
    GROUP BY SiteCode, CustomerNo, LTRIM(RTRIM(CustomerPartNo))
    UNION ALL
    SELECT u.SiteCode, u.CustomerCode, LTRIM(RTRIM(u.MAHANG)), 'DELIVERED'
    FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
    WHERE NULLIF(LTRIM(RTRIM(u.MAHANG)), N'') IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference x
                      WHERE x.SiteCode = u.SiteCode AND x.IsPresentInIfs = 1
                        AND LTRIM(RTRIM(x.CustomerPartNo)) = LTRIM(RTRIM(u.MAHANG)))
    GROUP BY u.SiteCode, u.CustomerCode, LTRIM(RTRIM(u.MAHANG))
) AS k
CROSS APPLY MES.fn_FVN_StockPartOfCustomerPart(k.SiteCode, k.CustomerNo, k.CustomerPartNo) AS r;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '101')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('101', N'Stock part of customer part: customer code -> Cross Reference -> Sales Part -> Inventory Part for delivery');
GO
SELECT SiteCode, CoverageStatus, COUNT(*) AS CustomerCodes FROM MES.vw_FVN_StockPartCoverage GROUP BY SiteCode, CoverageStatus ORDER BY SiteCode, CoverageStatus;
GO
SET NOEXEC OFF;
GO
