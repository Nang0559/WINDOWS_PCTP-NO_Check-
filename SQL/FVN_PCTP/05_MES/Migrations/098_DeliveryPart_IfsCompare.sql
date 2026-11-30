/*
 Migration 098: delivery part check against IFS (customer part -> factory part) and reconciliation with the legacy tbl_QR_ComparePart.

 Meaning of the legacy table: tbl_QR_ComparePart.PartNo = the CUSTOMER code (HVN label), PartNoCompare = the FACTORY code (FCC label).
 IFS equivalent (migration 097): Cross Reference.CustomerPartNo -> Sales Part -> Inventory Part (PART_NO = factory code).

 1. MES.fn_FVN_DeliveryPartCheck(@SiteCode, @CustomerNo, @CustomerPartNo, @FactoryPartNo)
      one row. CheckStatus: MATCH      the customer code resolves to the factory code that is on the FCC tem
                            MISMATCH   IFS knows the customer code but none of its Inventory Parts is the FCC tem code
                            NOT_FOUND  IFS has no active cross reference for this (Site, Customer, customer code)  -> caller may fall back to the legacy table
      Codes are compared without '-' and spaces, upper case (same normalization as the scan screens). Several Sales Parts for one
      customer code are allowed: the factory code on the tem only has to be one of them (membership test, never TOP 1).
 2. MES.vw_FVN_ComparePartReconcile
      every active tbl_QR_ComparePart row against IFS. ReconcileStatus: AGREE / IFS_DIFFERENT / ONLY_LEGACY. Run it BEFORE switching the screen.

 Read only; nothing is written. Apply after 097 in FVN_PCTP. SQL Server 2016 SP1+. Re-runnable.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 57820, 'Migration 098 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    THROW 57821, 'Migration 097 (IFS Sales Part) must be applied before 098.', 1;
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
        SELECT sp.InventoryPartNo
        FROM IFS.FVN_SalesPartCrossReference AS x
        JOIN IFS.FVN_SalesPart AS sp
          ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
        WHERE x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo AND x.IsPresentInIfs = 1
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N''))
            = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    )
    SELECT CASE WHEN (SELECT COUNT(*) FROM c) = 0 THEN 'NOT_FOUND'
                WHEN EXISTS (SELECT 1 FROM c
                             WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(c.InventoryPartNo)), N'-', N''), N' ', N''))
                                 = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))) THEN 'MATCH'
                ELSE 'MISMATCH' END AS CheckStatus,
           (SELECT COUNT(*) FROM c) AS CandidateCount
);
GO

IF OBJECT_ID(N'MES.vw_FVN_ComparePartReconcile', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComparePartReconcile;
GO
IF OBJECT_ID(N'dbo.tbl_QR_ComparePart', N'U') IS NULL
    PRINT N'dbo.tbl_QR_ComparePart not found: vw_FVN_ComparePartReconcile is not created.';
ELSE
    EXEC(N'
CREATE VIEW MES.vw_FVN_ComparePartReconcile
AS
/* Legacy mapping (customer code PartNo -> factory code PartNoCompare) against IFS. One row per legacy row x IFS cross reference;
   a legacy row IFS does not know is one row ONLY_LEGACY. IFS_DIFFERENT = IFS knows the customer code but with other factory code(s). */
WITH l AS
(
    SELECT cp.PartNo, cp.PartName, cp.PartNoCompare,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(cp.PartNo)), N''-'', N''''), N'' '', N'''')) AS NormCustomerPart,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(cp.PartNoCompare)), N''-'', N''''), N'' '', N'''')) AS NormFactoryPart
    FROM dbo.tbl_QR_ComparePart AS cp
    WHERE cp.IsActive = 1
),
i AS
(
    SELECT x.SiteCode, x.CustomerNo, x.CustomerPartNo, x.CatalogNo, sp.InventoryPartNo,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N''-'', N''''), N'' '', N'''')) AS NormCustomerPart,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(sp.InventoryPartNo)), N''-'', N''''), N'' '', N'''')) AS NormInventoryPart
    FROM IFS.FVN_SalesPartCrossReference AS x
    JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
    WHERE x.IsPresentInIfs = 1
)
SELECT l.PartNo AS LegacyCustomerPart, l.PartName, l.PartNoCompare AS LegacyFactoryPart,
       i.SiteCode, i.CustomerNo, i.CatalogNo, i.InventoryPartNo AS IfsFactoryPart,
       CASE WHEN i.CatalogNo IS NULL THEN ''ONLY_LEGACY''
            WHEN EXISTS (SELECT 1 FROM i AS j WHERE j.SiteCode = i.SiteCode AND j.CustomerNo = i.CustomerNo
                           AND j.NormCustomerPart = l.NormCustomerPart AND j.NormInventoryPart = l.NormFactoryPart) THEN ''AGREE''
            ELSE ''IFS_DIFFERENT'' END AS ReconcileStatus
FROM l LEFT JOIN i ON i.NormCustomerPart = l.NormCustomerPart;');
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '098')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('098', N'Delivery part check against IFS cross reference, ComparePart reconciliation view');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '098';
GO
