/*
 Migration 121: Bravo B20Item.Id -> ItemId5 of the 20-character production LOT, per Site + factory Inventory Part.

 Production LOT (20) = YYMMDD(6) + ItemId5(5) + Shift(2) + Line(3) + Machine(4). ItemId5 is the historical Bravo B20Item.Id (zero-padded to
 5 digits) that is already inside the LOT values of dbo.FVN_STOCKTP / SlotLot, so it must be the SAME number to reuse those LOTs.
 Migration 120 created MES.FVN_ProductionLotItemCodeMap (Site + Inventory Part -> ItemId5) and MES.usp_FVN_BuildProductionLotNo (refuses to build a
 LOT while the mapping is missing) but nothing filled the map. This migration adds:

 1. MES.vw_FVN_ProductionLotItemIdStatus  - every factory Inventory Part that IFS Sales Parts / MES variants can deliver (the same set as
    MES.vw_FVN_SalesPartInventoryVariantAdmin, available + active) with its ItemId5, the ItemId5 found inside the LOT values of
    dbo.FVN_STOCKTP for that part, and MapStatus: OK / MISSING_ITEM_ID / MISMATCH_STOCK_LOT.
 2. MES.vw_FVN_ProductionLotItemIdMapHub  - stage PRODUCTION_LOT_ITEM_ID (order 11) for the IFS map center cards.
 3. MES.usp_FVN_ProductionLotItemId_ImportBravo - reads Bravo dbo.B20Item of the SAME SQL Server instance (database name is a parameter, default
    B7R2_FCC, same pattern as migration 064) and fills the map. @DryRun = 1 (default) changes nothing and only reports.
    A part gets an ItemId5 only when the answer is unambiguous:
      1) B20Item.Code = Inventory PartNo (case / space insensitive), else
      2) B20Item.Code = CatalogNo of an available + active Sales Part / variant of that part.
    Skipped (listed with the reason, never guessed):
      NO_BRAVO_ITEM, MULTIPLE_BRAVO_IDS, ID_OVER_5_DIGITS, STOCK_LOT_MISMATCH (ItemId5 inside the STOCKTP LOT of that part is different),
      DIFFERS_FROM_EXISTING_MAP (existing mapping is never overwritten), DUPLICATE_ID_IN_BATCH, ID_USED_BY_OTHER_PART.
    Result sets: 1) one summary row, 2) the skipped rows.
 Manual entry for the skipped parts stays on MES.usp_FVN_ProductionLotItemCodeMap_Save (screen "Item ID LOT").

 Apply after 106 and 120 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+.
 Rollback: DROP PROCEDURE MES.usp_FVN_ProductionLotItemId_ImportBravo; DROP VIEW MES.vw_FVN_ProductionLotItemIdMapHub;
           DROP VIEW MES.vw_FVN_ProductionLotItemIdStatus; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '121';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55430, 'Migration 121 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '106')
    THROW 55431, 'Migration 106 must be applied before 121.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '120')
    THROW 55432, 'Migration 120 must be applied before 121.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionLotItemCodeMap', N'U') IS NULL
    THROW 55433, 'MES.FVN_ProductionLotItemCodeMap is missing (migration 120).', 1;
IF OBJECT_ID(N'MES.vw_FVN_SalesPartInventoryVariantAdmin', N'V') IS NULL
    THROW 55434, 'MES.vw_FVN_SalesPartInventoryVariantAdmin is missing (migration 106).', 1;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL
    THROW 55435, 'dbo.FVN_STOCKTP is missing.', 1;
GO

/* ------------------------------------------------------------------ 1. status per factory Inventory Part */
IF OBJECT_ID(N'MES.vw_FVN_ProductionLotItemIdStatus', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionLotItemIdStatus;
GO
CREATE VIEW MES.vw_FVN_ProductionLotItemIdStatus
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
)
SELECT sc.SiteCode, sc.PartNo, ip.Description, sc.CatalogNo, sc.CatalogCount,
       m.LegacyItemId5,
       CAST(sa.ItemId5 AS char(5)) AS StockLotItemId5,
       ISNULL(sa.IdCount, 0) AS StockLotItemIdCount,
       CASE WHEN m.LegacyItemId5 IS NULL THEN 'MISSING_ITEM_ID'
            WHEN sa.IdCount > 1 OR (sa.IdCount = 1 AND sa.ItemId5 <> m.LegacyItemId5) THEN 'MISMATCH_STOCK_LOT'
            ELSE 'OK' END AS MapStatus,
       m.Reason, m.CreatedBy, m.CreatedAtUtc, m.ModifiedBy, m.ModifiedAtUtc
FROM scope AS sc
LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sc.SiteCode AND ip.PartNo = sc.PartNo
LEFT JOIN MES.FVN_ProductionLotItemCodeMap AS m ON m.SiteCode = sc.SiteCode AND m.PartNo = sc.PartNo
LEFT JOIN stockAgg AS sa ON sa.SiteCode = sc.SiteCode AND sa.PartNo = sc.PartNo;
GO

/* ------------------------------------------------------------------ 2. stage for the IFS map center */
IF OBJECT_ID(N'MES.vw_FVN_ProductionLotItemIdMapHub', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionLotItemIdMapHub;
GO
CREATE VIEW MES.vw_FVN_ProductionLotItemIdMapHub
AS
SELECT s.SiteCode,
       CAST(N'PRODUCTION_LOT_ITEM_ID' AS nvarchar(30)) AS StageCode,
       CAST(11 AS int) AS StageOrder,
       COUNT(*) AS TotalCount,
       SUM(CASE WHEN s.MapStatus = 'OK' THEN 1 ELSE 0 END) AS MappedCount,
       SUM(CASE WHEN s.MapStatus <> 'OK' THEN 1 ELSE 0 END) AS PendingCount,
       MAX(ISNULL(s.ModifiedAtUtc, s.CreatedAtUtc)) AS LastSyncUtc
FROM MES.vw_FVN_ProductionLotItemIdStatus AS s
GROUP BY s.SiteCode;
GO

/* ------------------------------------------------------------------ 3. fill the map from Bravo B20Item */
IF OBJECT_ID(N'MES.usp_FVN_ProductionLotItemId_ImportBravo', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionLotItemId_ImportBravo AS RETURN 0;');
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
        PartNo        nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        CatalogNo     nvarchar(100) COLLATE DATABASE_DEFAULT NULL,
        ExistingId5   char(5) NULL,
        StockId5      char(5) NULL,
        StockIdCount  int NOT NULL
    );
    INSERT #Part (PartNo, CatalogNo, ExistingId5, StockId5, StockIdCount)
    SELECT PartNo, CatalogNo, LegacyItemId5, StockLotItemId5, StockLotItemIdCount
      FROM MES.vw_FVN_ProductionLotItemIdStatus WHERE SiteCode = @SiteCode;

    CREATE TABLE #Cand
    (
        PartNo    nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL,
        Priority  tinyint NOT NULL,
        BravoId   int NOT NULL,
        BravoCode nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL
    );
    /* 1) Bravo item code equals the Inventory PartNo. */
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT p.PartNo, 1, b.Id, b.Code FROM #Part AS p JOIN #Bravo AS b ON b.CodeKey = UPPER(p.PartNo);
    /* 2) Bravo item code equals the CatalogNo of an available + active Sales Part / variant of the part. */
    INSERT #Cand (PartNo, Priority, BravoId, BravoCode)
    SELECT p.PartNo, 2, b.Id, b.Code
      FROM #Part AS p
      JOIN MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
        ON v.SiteCode = @SiteCode AND v.FactoryPartNo = p.PartNo AND v.IsAvailable = 1 AND v.IsActive = 1
      JOIN #Bravo AS b ON b.CodeKey = UPPER(LTRIM(RTRIM(v.CatalogNo)));

    CREATE TABLE #Pick
    (
        PartNo    nvarchar(100) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        BravoId   int NULL,
        BravoCode nvarchar(100) COLLATE DATABASE_DEFAULT NULL,
        Source    varchar(24) NULL,
        Id5       char(5) NULL,
        Reason    varchar(32) NULL
    );
    ;WITH p1 AS (SELECT PartNo, COUNT(DISTINCT BravoId) AS n, MIN(BravoId) AS id, MIN(BravoCode) AS code FROM #Cand WHERE Priority = 1 GROUP BY PartNo),
          p2 AS (SELECT PartNo, COUNT(DISTINCT BravoId) AS n, MIN(BravoId) AS id, MIN(BravoCode) AS code FROM #Cand WHERE Priority = 2 GROUP BY PartNo)
    INSERT #Pick (PartNo, BravoId, BravoCode, Source, Reason)
    SELECT p.PartNo,
           CASE WHEN p1.n = 1 THEN p1.id WHEN p1.n IS NULL AND p2.n = 1 THEN p2.id END,
           CASE WHEN p1.n = 1 THEN p1.code WHEN p1.n IS NULL AND p2.n = 1 THEN p2.code END,
           CASE WHEN p1.n = 1 THEN 'CODE_EQ_PART' WHEN p1.n IS NULL AND p2.n = 1 THEN 'CODE_EQ_SALES_PART' END,
           CASE WHEN p1.n > 1 OR (p1.n IS NULL AND p2.n > 1) THEN 'MULTIPLE_BRAVO_IDS'
                WHEN p1.n IS NULL AND p2.n IS NULL THEN 'NO_BRAVO_ITEM' END
      FROM #Part AS p
      LEFT JOIN p1 ON p1.PartNo = p.PartNo
      LEFT JOIN p2 ON p2.PartNo = p.PartNo;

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
    SELECT k.PartNo, p.CatalogNo, k.BravoId, k.BravoCode, k.Id5 AS ItemId5, p.StockId5 AS StockLotItemId5, k.Reason
      FROM #Pick AS k JOIN #Part AS p ON p.PartNo = k.PartNo
     WHERE k.Reason IS NOT NULL AND k.Reason <> 'UNCHANGED'
     ORDER BY k.Reason, k.PartNo;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '121')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('121', N'Production LOT ItemId5 from Bravo B20Item.Id: status view, map center stage, import procedure');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '121';
GO
