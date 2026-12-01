/*
 Migration 123: ItemId5 import - the factory part that IS the Bravo item gets the Id; its variants are reported, not guessed.

 Symptom after 122: "gán được 0 | bỏ qua 786", every skipped row DUPLICATE_ID_IN_BATCH. Cause: a base part (22110-K35-J000) and its variants
 (22110-K35-J000-SEAL, 23237-GY6-9403-Y2-HEAT ...) all resolve to the SAME B20Item.Id (same customer code / Sales Part), and the duplicate guard
 skipped ALL of them, including the base part whose PartNo equals B20Item.Code. The zero-padding to five digits was never the problem
 (RIGHT('00000' + Id, 5) already ran for the 756 parts that were written).

 Change (only MES.usp_FVN_ProductionLotItemId_ImportBravo; same parameters and result sets as 122):
   - New skip reason VARIANT_SHARES_BRAVO_ID: the part's own PartNo is NOT the Bravo code while another factory part's PartNo IS that code.
     The part that equals the Bravo code now takes the Id (Source contains PART); the variants are listed with that reason.
   - DUPLICATE_ID_IN_BATCH stays for the rest: several parts, none equal to the Bravo code -> nobody gets the Id, manual decision.
   - Everything else is unchanged (no priority guessing for different Ids, STOCK_LOT_MISMATCH, existing map never overwritten, @DryRun = 1 default).
 Variants themselves still have no ItemId5. Whether variants may SHARE the base part's ItemId5 (drop the UNIQUE(SiteCode, LegacyItemId5)) or need their
 own number is a production decision (same 20-character LOT could repeat when base and variant run on one machine in one shift) - not changed here.

 Apply after 122 in FVN_PCTP. Re-runnable. Rollback: re-run migration 122; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '123'.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55460, 'Migration 123 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '122')
    THROW 55461, 'Migration 122 must be applied before 123.', 1;
GO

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
    /* A Bravo item is ONE customer item; its factory variants (-SEAL, -Y2-HEAT, -EXP ...) resolve to the same B20Item.Id through the shared
       customer code / Sales Part. ItemId5 is unique per Site + part (UQ_FVN_ProductionLotItemCodeMap_LegacyId), so only the factory part that IS
       the Bravo item (PartNo = B20Item.Code) may take that Id. A part whose own PartNo is not the Bravo code never takes an Id whose Bravo item
       code is the PartNo of another factory part - even when that other part is itself skipped (that Id still belongs to it). */
    UPDATE k SET Reason = 'VARIANT_SHARES_BRAVO_ID'
      FROM #Pick AS k
     WHERE k.Reason IS NULL
       AND NOT EXISTS (SELECT 1 FROM #Cand AS c WHERE c.PartNo = k.PartNo AND c.BravoId = k.BravoId AND c.Priority = 1)
       AND EXISTS (SELECT 1 FROM #Cand AS c2 WHERE c2.BravoId = k.BravoId AND c2.Priority = 1 AND c2.PartNo <> k.PartNo);
    /* Still more than one part for the same Id and none of them is the Bravo item itself: nobody gets it, listed for a manual decision. */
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

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '123')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('123', N'ItemId5 import: factory part equal to the Bravo code takes the Id, variants reported as VARIANT_SHARES_BRAVO_ID');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '123';
GO
