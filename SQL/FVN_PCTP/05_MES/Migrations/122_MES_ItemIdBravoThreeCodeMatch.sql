/*
 Migration 122: Bravo B20Item.Code is the CUSTOMER part code -> match Bravo against all three PCTP codes to get B20Item.Id (ItemId5).

 Migration 121 matched B20Item.Code only with the factory Inventory PartNo (priority 1) and the Sales Part CatalogNo (priority 2).
 In production Bravo defines B20Item.Code as the customer's part code (IFS Sales Part Cross Reference CUSTOMER_PART_NO), so most parts
 ended as NO_BRAVO_ITEM. This migration:

 1. MES.vw_FVN_PartCodeTriple          - one row per (Site, Sales Part, factory Inventory Part, customer) = the three code layers side by
                                         side (CatalogNo, FactoryPartNo, CustomerNo, CustomerPartNo). Customers come only from
                                         IFS.FVN_SalesPartCrossReference rows that still exist in IFS.
 2. MES.vw_FVN_SalesPartCustomerCodes  - per (Site, CatalogNo): customer count and "CustomerNo: CustomerPartNo" list for the variant screen.
 3. MES.vw_FVN_ProductionLotItemIdStatus - adds CustomerCount and CustomerPartNos (columns appended; existing columns unchanged).
 4. MES.usp_FVN_ProductionLotItemId_ImportBravo - candidates now come from ALL THREE codes:
      PART           B20Item.Code = Inventory PartNo
      SALES_PART     B20Item.Code = CatalogNo of an available + active Sales Part / variant of that part
      CUSTOMER_PART  B20Item.Code = CustomerPartNo of a Cross Reference of that Sales Part
    All matches of one part are compared. Exactly ONE distinct B20Item.Id is accepted (Source shows which codes agreed, e.g.
    PART+CUSTOMER_PART). Two or more different Ids are NEVER resolved by priority any more: the part is skipped as MULTIPLE_BRAVO_IDS
    and the candidate Ids are listed. All other guards of 121 are kept (STOCK_LOT_MISMATCH, DIFFERS_FROM_EXISTING_MAP,
    DUPLICATE_ID_IN_BATCH, ID_USED_BY_OTHER_PART, ID_OVER_5_DIGITS, NO_BRAVO_ITEM, existing map never overwritten, @DryRun = 1 default).
    Result sets: 1) summary row (unchanged), 2) skipped rows with extra columns CustomerPartNos, Candidates, Source.

 Apply after 121 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+ (string lists are built with FOR XML PATH).
 Rollback: re-run migration 121 (recreates the 121 procedure and view); DROP VIEW MES.vw_FVN_SalesPartCustomerCodes;
           DROP VIEW MES.vw_FVN_PartCodeTriple; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '122';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55450, 'Migration 122 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '121')
    THROW 55451, 'Migration 121 must be applied before 122.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
    THROW 55452, 'IFS.FVN_SalesPartCrossReference is missing (migration 097).', 1;
IF OBJECT_ID(N'MES.vw_FVN_ProductionLotItemIdStatus', N'V') IS NULL
    THROW 55453, 'MES.vw_FVN_ProductionLotItemIdStatus is missing (migration 121).', 1;
GO

/* ------------------------------------------------------------------ 1. the three code layers side by side */
IF OBJECT_ID(N'MES.vw_FVN_PartCodeTriple', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_PartCodeTriple AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_PartCodeTriple
AS
SELECT v.SiteCode, v.CatalogNo, v.FactoryPartNo, v.MappingSource, v.IsAvailable, v.IsActive,
       cr.CustomerNo,
       CONVERT(nvarchar(100), NULLIF(LTRIM(RTRIM(cr.CustomerPartNo)), N'')) AS CustomerPartNo
FROM MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
LEFT JOIN IFS.FVN_SalesPartCrossReference AS cr
       ON cr.SiteCode = v.SiteCode AND cr.CatalogNo = v.CatalogNo AND cr.IsPresentInIfs = 1
      AND NULLIF(LTRIM(RTRIM(cr.CustomerPartNo)), N'') IS NOT NULL;
GO

/* ------------------------------------------------------------------ 2. customer codes per Sales Part (variant screen) */
IF OBJECT_ID(N'MES.vw_FVN_SalesPartCustomerCodes', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_SalesPartCustomerCodes AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_SalesPartCustomerCodes
AS
SELECT g.SiteCode, g.CatalogNo,
       COUNT(*) AS CustomerCount,
       CONVERT(nvarchar(1000), STUFF((SELECT N'; ' + c.CustomerNo + N': ' + c.CustomerPartNo
                                        FROM IFS.FVN_SalesPartCrossReference AS c
                                       WHERE c.SiteCode = g.SiteCode AND c.CatalogNo = g.CatalogNo AND c.IsPresentInIfs = 1
                                         AND NULLIF(LTRIM(RTRIM(c.CustomerPartNo)), N'') IS NOT NULL
                                       ORDER BY c.CustomerNo, c.CustomerPartNo
                                         FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS CustomerPairs
FROM IFS.FVN_SalesPartCrossReference AS g
WHERE g.IsPresentInIfs = 1 AND NULLIF(LTRIM(RTRIM(g.CustomerPartNo)), N'') IS NOT NULL
GROUP BY g.SiteCode, g.CatalogNo;
GO

/* ------------------------------------------------------------------ 3. status view + customer codes (columns appended) */
ALTER VIEW MES.vw_FVN_ProductionLotItemIdStatus
AS
WITH scope AS
(
    SELECT v.SiteCode, v.FactoryPartNo AS PartNo, MIN(v.CatalogNo) AS CatalogNo, COUNT(DISTINCT v.CatalogNo) AS CatalogCount
    FROM MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
    WHERE v.IsAvailable = 1 AND v.IsActive = 1
    GROUP BY v.SiteCode, v.FactoryPartNo
),
stock AS
(
    /* ItemId5 = characters 7..11 of the LOT (works for the old 13-character and the 20-character key). */
    SELECT s.SiteCode, s.PART AS PartNo, SUBSTRING(s.LOT, 7, 5) AS ItemId5
    FROM dbo.FVN_STOCKTP AS s
    WHERE LEN(s.LOT) >= 11 AND SUBSTRING(s.LOT, 7, 5) NOT LIKE '%[^0-9]%'
    GROUP BY s.SiteCode, s.PART, SUBSTRING(s.LOT, 7, 5)
),
stockAgg AS
(
    SELECT SiteCode, PartNo, COUNT(*) AS IdCount, MIN(ItemId5) AS ItemId5 FROM stock GROUP BY SiteCode, PartNo
),
custPairs AS
(
    SELECT t.SiteCode, t.FactoryPartNo AS PartNo, t.CustomerNo, t.CustomerPartNo
    FROM MES.vw_FVN_PartCodeTriple AS t
    WHERE t.IsAvailable = 1 AND t.IsActive = 1 AND t.CustomerPartNo IS NOT NULL
    GROUP BY t.SiteCode, t.FactoryPartNo, t.CustomerNo, t.CustomerPartNo
)
SELECT sc.SiteCode, sc.PartNo, ip.Description, sc.CatalogNo, sc.CatalogCount,
       m.LegacyItemId5,
       CAST(sa.ItemId5 AS char(5)) AS StockLotItemId5,
       ISNULL(sa.IdCount, 0) AS StockLotItemIdCount,
       CASE WHEN m.LegacyItemId5 IS NULL THEN 'MISSING_ITEM_ID'
            WHEN sa.IdCount > 1 OR (sa.IdCount = 1 AND sa.ItemId5 <> m.LegacyItemId5) THEN 'MISMATCH_STOCK_LOT'
            ELSE 'OK' END AS MapStatus,
       m.Reason, m.CreatedBy, m.CreatedAtUtc, m.ModifiedBy, m.ModifiedAtUtc,
       ISNULL(cu.CustomerCount, 0) AS CustomerCount,
       cu.CustomerPartNos
FROM scope AS sc
LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sc.SiteCode AND ip.PartNo = sc.PartNo
LEFT JOIN MES.FVN_ProductionLotItemCodeMap AS m ON m.SiteCode = sc.SiteCode AND m.PartNo = sc.PartNo
LEFT JOIN stockAgg AS sa ON sa.SiteCode = sc.SiteCode AND sa.PartNo = sc.PartNo
OUTER APPLY
(
    SELECT COUNT(*) AS CustomerCount,
           CONVERT(nvarchar(1000), STUFF((SELECT N'; ' + c2.CustomerNo + N': ' + c2.CustomerPartNo
                                            FROM custPairs AS c2
                                           WHERE c2.SiteCode = sc.SiteCode AND c2.PartNo = sc.PartNo
                                           ORDER BY c2.CustomerNo, c2.CustomerPartNo
                                             FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'')) AS CustomerPartNos
    FROM custPairs AS c
    WHERE c.SiteCode = sc.SiteCode AND c.PartNo = sc.PartNo
) AS cu;
GO

/* ------------------------------------------------------------------ 4. import: compare all three codes against B20Item.Code */
ALTER PROCEDURE MES.usp_FVN_ProductionLotItemId_ImportBravo
    @SiteCode      nvarchar(30),
    @ActorCode     nvarchar(100),
    @BravoDatabase sysname = N'B7R2_FCC',
    @DryRun        bit = 1
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 55440, 'SiteCode is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 55441, 'ActorCode is required.', 1;
    IF @BravoDatabase IS NULL OR NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @BravoDatabase)
        THROW 55442, 'Bravo database was not found on this SQL Server instance.', 1;
    SET @DryRun = ISNULL(@DryRun, 1);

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
        PartNo           nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        CatalogNo        nvarchar(100) COLLATE DATABASE_DEFAULT NULL,
        CustomerPartNos  nvarchar(1000) COLLATE DATABASE_DEFAULT NULL,
        ExistingId5      char(5) NULL,
        StockId5         char(5) NULL,
        StockIdCount     int NOT NULL
    );
    INSERT #Part (PartNo, CatalogNo, CustomerPartNos, ExistingId5, StockId5, StockIdCount)
    SELECT PartNo, CatalogNo, CustomerPartNos, LegacyItemId5, StockLotItemId5, StockLotItemIdCount
      FROM MES.vw_FVN_ProductionLotItemIdStatus WHERE SiteCode = @SiteCode;

    /* Priority = code layer: 1 factory Inventory PartNo, 2 Sales Part CatalogNo, 3 customer CustomerPartNo. */
    CREATE TABLE #Cand
    (
        PartNo    nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL,
        Priority  tinyint NOT NULL,
        BravoId   int NOT NULL,
        BravoCode nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL
    );
    /* 1) PART: Bravo item code equals the Inventory PartNo. */
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT p.PartNo, 1, b.Id, b.Code FROM #Part AS p JOIN #Bravo AS b ON b.CodeKey = UPPER(p.PartNo);
    /* 2) SALES_PART: Bravo item code equals the CatalogNo of an available + active Sales Part / variant of the part. */
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT DISTINCT p.PartNo, 2, b.Id, b.Code
      FROM #Part AS p
      JOIN MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
        ON v.SiteCode = @SiteCode AND v.FactoryPartNo = p.PartNo AND v.IsAvailable = 1 AND v.IsActive = 1
      JOIN #Bravo AS b ON b.CodeKey = UPPER(LTRIM(RTRIM(v.CatalogNo))) COLLATE DATABASE_DEFAULT;
    /* 3) CUSTOMER_PART: Bravo item code equals the CustomerPartNo of a Cross Reference of that Sales Part (Bravo Code = customer code). */
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT DISTINCT p.PartNo, 3, b.Id, b.Code
      FROM #Part AS p
      JOIN MES.vw_FVN_PartCodeTriple AS t
        ON t.SiteCode = @SiteCode AND t.FactoryPartNo = p.PartNo AND t.IsAvailable = 1 AND t.IsActive = 1
       AND t.CustomerPartNo IS NOT NULL
      JOIN #Bravo AS b ON b.CodeKey = UPPER(LTRIM(RTRIM(t.CustomerPartNo))) COLLATE DATABASE_DEFAULT;

    CREATE TABLE #Pick
    (
        PartNo     nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        BravoId    int NULL,
        BravoCode  nvarchar(100) COLLATE DATABASE_DEFAULT NULL,
        Source     varchar(40) NULL,
        Id5        char(5) NULL,
        Reason     varchar(32) NULL,
        Candidates nvarchar(500) COLLATE DATABASE_DEFAULT NULL
    );
    /* All matches of one part are compared: one distinct Bravo Id = accepted; several different Ids = never decided by priority. */
    ;WITH agg AS
    (
        SELECT PartNo, COUNT(DISTINCT BravoId) AS n, MIN(BravoId) AS id FROM #Cand GROUP BY PartNo
    )
    INSERT #Pick (PartNo, BravoId, Source, Reason)
    SELECT p.PartNo,
           CASE WHEN a.n = 1 THEN a.id END,
           CASE WHEN a.n = 1 THEN src.Tag END,
           CASE WHEN a.n > 1 THEN 'MULTIPLE_BRAVO_IDS' WHEN a.n IS NULL THEN 'NO_BRAVO_ITEM' END
      FROM #Part AS p
      LEFT JOIN agg AS a ON a.PartNo = p.PartNo
      OUTER APPLY
      (
          SELECT STUFF(CASE WHEN MAX(CASE WHEN c.Priority = 1 THEN 1 ELSE 0 END) = 1 THEN '+PART' ELSE '' END
                     + CASE WHEN MAX(CASE WHEN c.Priority = 2 THEN 1 ELSE 0 END) = 1 THEN '+SALES_PART' ELSE '' END
                     + CASE WHEN MAX(CASE WHEN c.Priority = 3 THEN 1 ELSE 0 END) = 1 THEN '+CUSTOMER_PART' ELSE '' END, 1, 1, '') AS Tag
            FROM #Cand AS c WHERE c.PartNo = p.PartNo AND c.BravoId = a.id
      ) AS src;

    UPDATE k SET BravoCode = (SELECT MIN(c.BravoCode) FROM #Cand AS c WHERE c.PartNo = k.PartNo AND c.BravoId = k.BravoId)
      FROM #Pick AS k WHERE k.BravoId IS NOT NULL;
    UPDATE k SET Candidates = CONVERT(nvarchar(500), STUFF((SELECT N'; ' + CONVERT(nvarchar(10), c.BravoId) + N' (' + c.BravoCode + N')'
                                                              FROM #Cand AS c WHERE c.PartNo = k.PartNo
                                                             GROUP BY c.BravoId, c.BravoCode
                                                             ORDER BY c.BravoId
                                                               FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N''))
      FROM #Pick AS k WHERE k.Reason = 'MULTIPLE_BRAVO_IDS';

    UPDATE #Pick SET Reason = 'ID_OVER_5_DIGITS' WHERE Reason IS NULL AND (BravoId < 0 OR BravoId > 99999);
    UPDATE #Pick SET Id5 = RIGHT('00000' + CONVERT(varchar(10), BravoId), 5) WHERE Reason IS NULL;

    /* The ItemId5 already inside the STOCKTP LOT values of that part wins over Bravo: a different number means the Bravo match is wrong. */
    UPDATE k SET Reason = 'STOCK_LOT_MISMATCH'
      FROM #Pick AS k JOIN #Part AS p ON p.PartNo = k.PartNo
     WHERE k.Reason IS NULL AND p.StockIdCount > 0 AND (p.StockIdCount > 1 OR p.StockId5 <> k.Id5);
    UPDATE k SET Reason = 'DIFFERS_FROM_EXISTING_MAP'
      FROM #Pick AS k JOIN #Part AS p ON p.PartNo = k.PartNo
     WHERE k.Reason IS NULL AND p.ExistingId5 IS NOT NULL AND p.ExistingId5 <> k.Id5;
    UPDATE k SET Reason = 'UNCHANGED'
      FROM #Pick AS k JOIN #Part AS p ON p.PartNo = k.PartNo
     WHERE k.Reason IS NULL AND p.ExistingId5 = k.Id5;
    ;WITH d AS (SELECT Id5 FROM #Pick WHERE Reason IS NULL GROUP BY Id5 HAVING COUNT(*) > 1)
    UPDATE k SET Reason = 'DUPLICATE_ID_IN_BATCH' FROM #Pick AS k JOIN d ON d.Id5 = k.Id5 WHERE k.Reason IS NULL;
    UPDATE k SET Reason = 'ID_USED_BY_OTHER_PART'
      FROM #Pick AS k
     WHERE k.Reason IS NULL
       AND EXISTS (SELECT 1 FROM MES.FVN_ProductionLotItemCodeMap AS m
                    WHERE m.SiteCode = @SiteCode AND m.LegacyItemId5 = k.Id5 AND m.PartNo <> k.PartNo);

    DECLARE @Total int = (SELECT COUNT(*) FROM #Pick),
            @WillInsert int = (SELECT COUNT(*) FROM #Pick WHERE Reason IS NULL),
            @Unchanged int = (SELECT COUNT(*) FROM #Pick WHERE Reason = 'UNCHANGED'),
            @Skipped int = (SELECT COUNT(*) FROM #Pick WHERE Reason IS NOT NULL AND Reason <> 'UNCHANGED');

    IF @DryRun = 0 AND @WillInsert > 0
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
            INSERT MES.FVN_ProductionLotItemCodeMap (SiteCode, PartNo, LegacyItemId5, Reason, CreatedBy)
            SELECT @SiteCode, k.PartNo, k.Id5,
                   CONCAT(N'Bravo B20Item.Id ', k.BravoId, N' (', k.BravoCode, N') - ', k.Source),
                   @ActorCode
              FROM #Pick AS k
             WHERE k.Reason IS NULL
               AND NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionLotItemCodeMap AS m WITH (UPDLOCK, HOLDLOCK)
                                WHERE m.SiteCode = @SiteCode AND (m.PartNo = k.PartNo OR m.LegacyItemId5 = k.Id5));
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;

    SELECT @Total AS TotalParts, @WillInsert AS InsertRows, @Unchanged AS UnchangedRows, @Skipped AS SkippedRows, @DryRun AS DryRun;
    SELECT k.PartNo, p.CatalogNo, p.CustomerPartNos, k.BravoId, k.BravoCode, k.Id5 AS ItemId5, p.StockId5 AS StockLotItemId5,
           k.Reason, k.Candidates, k.Source
      FROM #Pick AS k JOIN #Part AS p ON p.PartNo = k.PartNo
     WHERE k.Reason IS NOT NULL AND k.Reason <> 'UNCHANGED'
     ORDER BY k.Reason, k.PartNo;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '122')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('122', N'Bravo B20Item.Code = customer code: ItemId5 import compares Inventory PartNo, CatalogNo and CustomerPartNo');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '122';
GO
