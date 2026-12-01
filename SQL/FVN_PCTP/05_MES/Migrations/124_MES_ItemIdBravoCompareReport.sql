/*
 Migration 124: read-only report "which Bravo B20Item.Id does each of the three PCTP codes find?" for every factory Inventory Part of a Site.

 The ItemId5 import (122/123) compares B20Item.Code with the Inventory PartNo, the CatalogNo and the CustomerPartNo, but the result only shows the
 final decision. This procedure shows the comparison itself, one row per factory part, so a skipped / unmatched part can be checked by eye:
     ByPart      Bravo items whose Code = Inventory PartNo                  ("Id (Code); Id (Code)")
     ByCatalog   Bravo items whose Code = CatalogNo of an available + active Sales Part / variant of the part
     ByCustomer  Bravo items whose Code = CustomerPartNo of a Cross Reference of that Sales Part
     DistinctIds number of different B20Item.Id found by the three codes together (OR over the three codes)
     Verdict     NO_MATCH (no code is in Bravo) | SINGLE_SOURCE (one Id, found by one code) | AGREE (one Id, found by two or three codes)
                 | CONFLICT (two or more different Ids: the import skips it, decide by hand)
 It also lists the codes that were compared (CatalogNos, CustomerPartNos). It changes no data.

 Apply after 123 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+.
 Rollback: DROP PROCEDURE MES.usp_FVN_ProductionLotItemId_BravoCompare, then remove the version 124 row from the schema migration table.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55470, 'Migration 124 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '123')
    THROW 55471, 'Migration 123 must be applied before 124.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionLotItemId_BravoCompare', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionLotItemId_BravoCompare AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionLotItemId_BravoCompare
    @SiteCode      nvarchar(30),
    @BravoDatabase sysname = N'B7R2_FCC',
    @PartNo        nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @PartNo = NULLIF(LTRIM(RTRIM(@PartNo)), N'');
    IF @SiteCode = N'' THROW 55472, 'SiteCode is required.', 1;
    IF @BravoDatabase IS NULL OR NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @BravoDatabase)
        THROW 55473, 'Bravo database was not found on this SQL Server instance.', 1;

    CREATE TABLE #Bravo
    (
        Id      int NOT NULL,
        Code    nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL,
        CodeKey nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL
    );
    DECLARE @sql nvarchar(max) = N'
    INSERT #Bravo (Id, Code, CodeKey)
    SELECT b.Id,
           LTRIM(RTRIM(CONVERT(nvarchar(100), b.Code))),
           UPPER(LTRIM(RTRIM(CONVERT(nvarchar(100), b.Code))))
      FROM ' + QUOTENAME(@BravoDatabase) + N'.dbo.B20Item AS b
     WHERE ISNULL(b.IsGroup, 0) = 0 AND b.Id IS NOT NULL
       AND b.Code IS NOT NULL AND LTRIM(RTRIM(CONVERT(nvarchar(100), b.Code))) <> N'''';';
    EXEC sys.sp_executesql @sql;

    CREATE TABLE #Part
    (
        PartNo          nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        CatalogNo       nvarchar(100) COLLATE DATABASE_DEFAULT NULL,
        CustomerPartNos nvarchar(1000) COLLATE DATABASE_DEFAULT NULL,
        ExistingId5     char(5) NULL,
        StockId5        char(5) NULL,
        MapStatus       varchar(20) NULL
    );
    INSERT #Part (PartNo, CatalogNo, CustomerPartNos, ExistingId5, StockId5, MapStatus)
    SELECT PartNo, CatalogNo, CustomerPartNos, LegacyItemId5, StockLotItemId5, MapStatus
      FROM MES.vw_FVN_ProductionLotItemIdStatus
     WHERE SiteCode = @SiteCode AND (@PartNo IS NULL OR PartNo = @PartNo);

    /* Priority = code layer: 1 factory Inventory PartNo, 2 Sales Part CatalogNo, 3 customer CustomerPartNo (same rules as the import). */
    CREATE TABLE #Cand
    (
        PartNo    nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL,
        Priority  tinyint NOT NULL,
        BravoId   int NOT NULL,
        BravoCode nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL
    );
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT p.PartNo, 1, b.Id, b.Code FROM #Part AS p JOIN #Bravo AS b ON b.CodeKey = UPPER(p.PartNo);
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT DISTINCT p.PartNo, 2, b.Id, b.Code
      FROM #Part AS p
      JOIN MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
        ON v.SiteCode = @SiteCode AND v.FactoryPartNo = p.PartNo AND v.IsAvailable = 1 AND v.IsActive = 1
      JOIN #Bravo AS b ON b.CodeKey = UPPER(LTRIM(RTRIM(v.CatalogNo))) COLLATE DATABASE_DEFAULT;
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT DISTINCT p.PartNo, 3, b.Id, b.Code
      FROM #Part AS p
      JOIN MES.vw_FVN_PartCodeTriple AS t
        ON t.SiteCode = @SiteCode AND t.FactoryPartNo = p.PartNo AND t.IsAvailable = 1 AND t.IsActive = 1
       AND t.CustomerPartNo IS NOT NULL
      JOIN #Bravo AS b ON b.CodeKey = UPPER(LTRIM(RTRIM(t.CustomerPartNo))) COLLATE DATABASE_DEFAULT;

    SELECT p.PartNo,
           CONVERT(nvarchar(1000), STUFF((SELECT N'; ' + v.CatalogNo
                                            FROM MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
                                           WHERE v.SiteCode = @SiteCode AND v.FactoryPartNo = p.PartNo AND v.IsAvailable = 1 AND v.IsActive = 1
                                           GROUP BY v.CatalogNo ORDER BY v.CatalogNo
                                             FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS CatalogNos,
           p.CustomerPartNos,
           CONVERT(nvarchar(500), STUFF((SELECT N'; ' + CONVERT(nvarchar(10), c.BravoId) + N' (' + c.BravoCode + N')'
                                           FROM #Cand AS c WHERE c.PartNo = p.PartNo AND c.Priority = 1
                                          GROUP BY c.BravoId, c.BravoCode ORDER BY c.BravoId
                                            FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS ByPart,
           CONVERT(nvarchar(500), STUFF((SELECT N'; ' + CONVERT(nvarchar(10), c.BravoId) + N' (' + c.BravoCode + N')'
                                           FROM #Cand AS c WHERE c.PartNo = p.PartNo AND c.Priority = 2
                                          GROUP BY c.BravoId, c.BravoCode ORDER BY c.BravoId
                                            FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS ByCatalog,
           CONVERT(nvarchar(500), STUFF((SELECT N'; ' + CONVERT(nvarchar(10), c.BravoId) + N' (' + c.BravoCode + N')'
                                           FROM #Cand AS c WHERE c.PartNo = p.PartNo AND c.Priority = 3
                                          GROUP BY c.BravoId, c.BravoCode ORDER BY c.BravoId
                                            FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS ByCustomer,
           ISNULL(x.DistinctIds, 0) AS DistinctIds,
           ISNULL(x.SourceCount, 0) AS SourceCount,
           CONVERT(varchar(16), CASE WHEN ISNULL(x.DistinctIds, 0) = 0 THEN 'NO_MATCH'
                                     WHEN x.DistinctIds > 1 THEN 'CONFLICT'
                                     WHEN x.SourceCount = 1 THEN 'SINGLE_SOURCE'
                                     ELSE 'AGREE' END) AS Verdict,
           p.ExistingId5 AS LegacyItemId5,
           p.StockId5 AS StockLotItemId5,
           p.MapStatus
      FROM #Part AS p
      OUTER APPLY (SELECT COUNT(DISTINCT c.BravoId) AS DistinctIds, COUNT(DISTINCT c.Priority) AS SourceCount
                     FROM #Cand AS c WHERE c.PartNo = p.PartNo) AS x
     ORDER BY CASE WHEN ISNULL(x.DistinctIds, 0) = 0 THEN 0 WHEN x.DistinctIds > 1 THEN 1 ELSE 2 END, p.PartNo;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '124')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('124', N'Read-only report: Bravo B20Item.Id found by Inventory PartNo, CatalogNo and CustomerPartNo per factory part');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '124';
GO
