/*
 Migration 106: MES-managed factory variants and FCC-selected delivery PartNo.

 Three code layers:
   CustomerPartNo -> IFS Cross Reference -> CatalogNo (Sales Part)
   -> default InventoryPartNo + active MES variants -> allowed factory PartNo set.
 IFS remains authoritative for customer-to-sales/default-inventory mapping.
 MES.FVN_SalesPartInventoryVariant is additive; IFS sync never writes it.
 FCC factory label selects the actual PartNo. Never choose a variant by TOP 1 / MIN.
 Requires 102, 103, 105. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55470, 'Migration 106 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '102')
    THROW 55471, 'Migration 102 must be applied before 106.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '103')
    THROW 55472, 'Migration 103 must be applied before 106.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '105')
    THROW 55473, 'Migration 105 must be applied before 106.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL
    THROW 55474, 'IFS Sales Part / Inventory Part mirrors are missing.', 1;
GO

/* MES-owned list of additional factory Inventory Parts allowed for one Sales Part.
   The default InventoryPartNo remains sourced from IFS.FVN_SalesPart. */
IF OBJECT_ID(N'MES.FVN_SalesPartInventoryVariant', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_SalesPartInventoryVariant
    (
        SiteCode         nvarchar(30)  NOT NULL,
        CatalogNo        nvarchar(100) NOT NULL,
        InventoryPartNo  nvarchar(100) NOT NULL,
        IsActive         bit           NOT NULL CONSTRAINT DF_MES_FVN_SPVariant_Active DEFAULT (1),
        Reason           nvarchar(500) NULL,
        CreatedBy        nvarchar(100) NULL,
        CreatedAtUtc     datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPVariant_Created DEFAULT (SYSUTCDATETIME()),
        ModifiedBy       nvarchar(100) NULL,
        ModifiedAtUtc    datetime2(3)  NULL,
        CONSTRAINT PK_MES_FVN_SalesPartInventoryVariant PRIMARY KEY (SiteCode, CatalogNo, InventoryPartNo),
        CONSTRAINT FK_MES_FVN_SPVariant_SalesPart FOREIGN KEY (SiteCode, CatalogNo)
            REFERENCES IFS.FVN_SalesPart (SiteCode, CatalogNo),
        CONSTRAINT FK_MES_FVN_SPVariant_InventoryPart FOREIGN KEY (SiteCode, InventoryPartNo)
            REFERENCES IFS.FVN_InventoryPart (SiteCode, PartNo)
    );
END;
GO

/* Management view: default IFS Inventory Part and MES variants. */
IF OBJECT_ID(N'MES.vw_FVN_SalesPartInventoryVariantAdmin', N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_SalesPartInventoryVariantAdmin;
GO
CREATE VIEW MES.vw_FVN_SalesPartInventoryVariantAdmin
AS
SELECT sp.SiteCode, sp.CatalogNo, sp.InventoryPartNo AS FactoryPartNo,
       CONVERT(varchar(12), 'IFS_DEFAULT') AS MappingSource,
       CONVERT(bit, CASE WHEN sp.IsPresentInIfs = 1
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart, N'')))) IN (N'Y', N'YES', N'1', N'TRUE', N'ACTIVE')
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus, N'')))) NOT IN (N'N', N'NO', N'0', N'FALSE', N'INACTIVE', N'OBSOLETE', N'BLOCKED', N'CLOSED') AND ip.PartNo IS NOT NULL THEN 1 ELSE 0 END) AS IsAvailable,
       CONVERT(bit, 1) AS IsActive,
       CONVERT(nvarchar(500), NULL) AS Reason,
       CONVERT(nvarchar(100), NULL) AS CreatedBy,
       CONVERT(nvarchar(100), NULL) AS ModifiedBy,
       sp.SyncedAtUtc AS UpdatedAtUtc
FROM IFS.FVN_SalesPart AS sp
LEFT JOIN IFS.FVN_InventoryPart AS ip
  ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
UNION ALL
SELECT v.SiteCode, v.CatalogNo, v.InventoryPartNo,
       CONVERT(varchar(12), 'MES_VARIANT'),
       CONVERT(bit, CASE WHEN sp.IsPresentInIfs = 1
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart, N'')))) IN (N'Y', N'YES', N'1', N'TRUE', N'ACTIVE')
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus, N'')))) NOT IN (N'N', N'NO', N'0', N'FALSE', N'INACTIVE', N'OBSOLETE', N'BLOCKED', N'CLOSED') AND ip.PartNo IS NOT NULL THEN 1 ELSE 0 END),
       v.IsActive, v.Reason, v.CreatedBy, v.ModifiedBy, v.ModifiedAtUtc
FROM MES.FVN_SalesPartInventoryVariant AS v
JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = v.SiteCode AND sp.CatalogNo = v.CatalogNo
LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = v.SiteCode AND ip.PartNo = v.InventoryPartNo;
GO

/* Audited save for MES-owned variants. IFS sync never calls or overwrites this procedure/table. */
CREATE OR ALTER PROCEDURE MES.usp_FVN_SalesPartInventoryVariant_Save
    @SiteCode nvarchar(30),
    @CatalogNo nvarchar(100),
    @InventoryPartNo nvarchar(100),
    @IsActive bit,
    @Reason nvarchar(500) = NULL,
    @UserName nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @CatalogNo = LTRIM(RTRIM(ISNULL(@CatalogNo, N'')));
    SET @InventoryPartNo = LTRIM(RTRIM(ISNULL(@InventoryPartNo, N'')));
    SET @UserName = NULLIF(LTRIM(RTRIM(@UserName)), N'');
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');

    IF @SiteCode = N'' OR @CatalogNo = N'' OR @InventoryPartNo = N''
        THROW 55488, N'SiteCode, CatalogNo and InventoryPartNo are required.', 1;
    IF @IsActive IS NULL OR @UserName IS NULL
        THROW 55492, N'Active status and audit user are required.', 1;
    IF @IsActive = 1 AND @Reason IS NULL
        THROW 55493, N'A reason is required when activating a factory variant.', 1;
    IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SalesPart
                   WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
                     AND NULLIF(LTRIM(RTRIM(InventoryPartNo)), N'') IS NOT NULL)
        THROW 55489, N'Sales Part is not active in the IFS mirror for this Site.', 1;
    IF NOT EXISTS (SELECT 1 FROM IFS.FVN_InventoryPart
                   WHERE SiteCode = @SiteCode AND PartNo = @InventoryPartNo)
        THROW 55490, N'Inventory Part is not present in the IFS mirror for this Site.', 1;
    IF EXISTS (SELECT 1 FROM IFS.FVN_SalesPart
               WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo AND InventoryPartNo = @InventoryPartNo)
        THROW 55491, N'This is the IFS default Inventory Part; do not duplicate it as a MES variant.', 1;

    BEGIN TRANSACTION;
    IF EXISTS (SELECT 1 FROM MES.FVN_SalesPartInventoryVariant WITH (UPDLOCK, HOLDLOCK)
               WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo AND InventoryPartNo = @InventoryPartNo)
    BEGIN
        UPDATE MES.FVN_SalesPartInventoryVariant
           SET IsActive = @IsActive, Reason = @Reason,
               ModifiedBy = @UserName, ModifiedAtUtc = SYSUTCDATETIME()
        WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo AND InventoryPartNo = @InventoryPartNo;
    END
    ELSE
    BEGIN
        INSERT MES.FVN_SalesPartInventoryVariant
            (SiteCode, CatalogNo, InventoryPartNo, IsActive, Reason, CreatedBy)
        VALUES
            (@SiteCode, @CatalogNo, @InventoryPartNo, @IsActive, @Reason, @UserName);
    END;
    COMMIT TRANSACTION;
END;
GO

/* Replace the 102 candidate function so it includes MES variants.
   Candidate matching is normalized consistently: trim, remove hyphens/spaces, case-insensitive.
   One output row per factory PartNo; conversion flags inherit from Cross Reference + Sales Part. */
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
    WITH refs AS
    (
        SELECT COUNT(*) AS RefRows
        FROM IFS.FVN_SalesPartCrossReference AS xr
        WHERE xr.SiteCode = @SiteCode AND xr.IsPresentInIfs = 1
          AND NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NOT NULL
          AND xr.CustomerNo = LTRIM(RTRIM(@CustomerNo))
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(xr.CustomerPartNo)), N'-', N''), N' ', N'')) =
              UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    ),
    base AS
    (
        SELECT xr.CatalogNo, ip.PartNo AS StockPartNo,
               CASE WHEN (xr.ConvFactor IS NOT NULL AND ABS(xr.ConvFactor - 1) > 0.0000001)
                       OR (sp.ConvFactor IS NOT NULL AND sp.InvertedConvFactor IS NOT NULL AND sp.InvertedConvFactor <> 0
                           AND ABS(sp.ConvFactor / sp.InvertedConvFactor - 1) > 0.0000001)
                    THEN 1 ELSE 0 END AS ConvRequired,
               CASE WHEN sp.ConvFactor IS NULL OR sp.InvertedConvFactor IS NULL OR sp.InvertedConvFactor = 0
                    THEN 1 ELSE 0 END AS ConvUnknown
        FROM IFS.FVN_SalesPartCrossReference AS xr
        JOIN IFS.FVN_SalesPart AS sp
          ON sp.SiteCode = xr.SiteCode AND sp.CatalogNo = xr.CatalogNo AND sp.IsPresentInIfs = 1
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart, N'')))) IN (N'Y', N'YES', N'1', N'TRUE', N'ACTIVE')
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus, N'')))) NOT IN (N'N', N'NO', N'0', N'FALSE', N'INACTIVE', N'OBSOLETE', N'BLOCKED', N'CLOSED')
        JOIN IFS.FVN_InventoryPart AS ip
          ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
        WHERE xr.SiteCode = @SiteCode AND xr.IsPresentInIfs = 1
          AND NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NOT NULL
          AND xr.CustomerNo = LTRIM(RTRIM(@CustomerNo))
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(xr.CustomerPartNo)), N'-', N''), N' ', N'')) =
              UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
    ),
    allParts AS
    (
        SELECT CatalogNo, StockPartNo, ConvRequired, ConvUnknown FROM base
        UNION ALL
        SELECT b.CatalogNo, ip.PartNo, b.ConvRequired, b.ConvUnknown
        FROM base AS b
        JOIN MES.FVN_SalesPartInventoryVariant AS v
          ON v.SiteCode = @SiteCode AND v.CatalogNo = b.CatalogNo AND v.IsActive = 1
        JOIN IFS.FVN_InventoryPart AS ip
          ON ip.SiteCode = v.SiteCode AND ip.PartNo = v.InventoryPartNo
        WHERE ip.PartNo IS NOT NULL
    ),
    aggregated AS
    (
        SELECT StockPartNo, MIN(CatalogNo) AS CatalogNo, COUNT(DISTINCT CatalogNo) AS CatalogCount,
               CASE WHEN SUM(ConvRequired) > 0 THEN 'REQUIRED'
                    WHEN SUM(ConvUnknown) > 0 THEN 'UNKNOWN' ELSE 'NONE' END AS QtyConversion
        FROM allParts
        GROUP BY StockPartNo
    )
    SELECT a.StockPartNo, a.CatalogNo, a.CatalogCount,
           CONVERT(varchar(20), 'CROSS_REF') AS SourceKind, a.QtyConversion
    FROM aggregated AS a
    UNION ALL
    /* Direct Inventory Part is allowed only when there is no active Cross Reference for this code/customer. */
    SELECT ip.PartNo, CONVERT(nvarchar(100), NULL), 0,
           CONVERT(varchar(20), 'DIRECT_INVENTORY'), CONVERT(varchar(20), 'NONE')
    FROM IFS.FVN_InventoryPart AS ip CROSS JOIN refs
    WHERE refs.RefRows = 0 AND NULLIF(LTRIM(RTRIM(@CustomerNo)), N'') IS NOT NULL AND ip.SiteCode = @SiteCode
      AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ip.PartNo)), N'-', N''), N' ', N'')) =
          UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
);
GO

CREATE VIEW MES.vw_FVN_StockPartVariants
AS
WITH pairs AS
(
    SELECT DISTINCT xr.SiteCode, xr.CustomerNo, LTRIM(RTRIM(xr.CustomerPartNo)) AS CustomerPartNo
    FROM IFS.FVN_SalesPartCrossReference AS xr
    WHERE xr.IsPresentInIfs = 1 AND NULLIF(LTRIM(RTRIM(xr.CustomerPartNo)), N'') IS NOT NULL
),
c AS
(
    SELECT p.SiteCode, p.CustomerNo, p.CustomerPartNo, k.StockPartNo, k.CatalogNo, k.CatalogCount, k.QtyConversion,
           COUNT(*) OVER (PARTITION BY p.SiteCode, p.CustomerNo, p.CustomerPartNo) AS VariantCount
    FROM pairs AS p
    CROSS APPLY MES.fn_FVN_StockPartCandidates(p.SiteCode, p.CustomerNo, p.CustomerPartNo) AS k
)
SELECT c.SiteCode, c.CustomerNo, c.CustomerPartNo, c.StockPartNo, c.CatalogNo, c.VariantCount, c.QtyConversion,
       ISNULL((SELECT SUM(ISNULL(s.SLCONLAI, 0)) FROM dbo.vFVN_STOCKTP AS s
               WHERE s.SiteCode = c.SiteCode AND s.PART = c.StockPartNo), 0) AS OnHand
FROM c WHERE c.VariantCount > 1;
GO

/* FCC label check: candidate membership, with unit-conversion fail-closed behavior. */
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
        SELECT k.StockPartNo, k.CatalogNo, k.CatalogCount, k.SourceKind, k.QtyConversion,
               UPPER(REPLACE(REPLACE(LTRIM(RTRIM(k.StockPartNo)), N'-', N''), N' ', N'')) AS NormPart
        FROM MES.fn_FVN_StockPartCandidates(@SiteCode, @CustomerNo, @CustomerPartNo) AS k
    ),
    m AS
    (
        SELECT COUNT(DISTINCT StockPartNo) AS MatchPartCount,
               COUNT(DISTINCT CatalogNo) AS MatchCatalogCount,
               MAX(CASE WHEN CatalogCount > 1 THEN 1 ELSE 0 END) AS CatalogAmbiguous,
               MAX(CASE WHEN SourceKind = 'DIRECT_INVENTORY' THEN 1 ELSE 0 END) AS DirectMatch,
               MIN(StockPartNo) AS StockPartNo,
               CASE WHEN MAX(CASE WHEN QtyConversion = 'REQUIRED' THEN 1 ELSE 0 END) = 1 THEN 'REQUIRED'
                    WHEN MAX(CASE WHEN QtyConversion = 'UNKNOWN' THEN 1 ELSE 0 END) = 1 THEN 'UNKNOWN'
                    ELSE 'NONE' END AS QtyConversion
        FROM c
        WHERE NormPart = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
    )
    SELECT CASE WHEN (SELECT COUNT(*) FROM c) = 0 THEN 'NOT_FOUND'
                WHEN (SELECT MatchPartCount FROM m) = 0 THEN 'MISMATCH'
                WHEN (SELECT MatchPartCount FROM m) > 1 THEN 'MISMATCH'
                WHEN (SELECT DirectMatch FROM m) = 1 THEN 'MISMATCH'
                WHEN (SELECT MatchCatalogCount FROM m) <> 1 THEN 'MISMATCH'
                WHEN (SELECT CatalogAmbiguous FROM m) = 1 THEN 'MISMATCH'
                WHEN (SELECT QtyConversion FROM m) = 'NONE' THEN 'MATCH'
                ELSE 'MATCH_CONVERSION' END AS CheckStatus,
           (SELECT COUNT(DISTINCT StockPartNo) FROM c) AS CandidateCount,
           CASE WHEN (SELECT MatchPartCount FROM m) = 1
                     AND (SELECT DirectMatch FROM m) = 0
                     AND (SELECT MatchCatalogCount FROM m) = 1
                     AND (SELECT CatalogAmbiguous FROM m) = 0
                THEN (SELECT StockPartNo FROM m) ELSE NULL END AS MatchedStockPartNo,
           CASE WHEN (SELECT MatchPartCount FROM m) = 1
                     AND (SELECT DirectMatch FROM m) = 0
                     AND (SELECT MatchCatalogCount FROM m) = 1
                     AND (SELECT CatalogAmbiguous FROM m) = 0
                THEN (SELECT QtyConversion FROM m) ELSE NULL END AS MatchedQtyConversion
);
GO

/* Save-time keys: never assign a PartNo by MIN when several candidates exist.
   If the row already carries a scanned FCC PartNo, retain it only when it is a valid candidate;
   CatalogNo is selected only when uniquely associated with that chosen PartNo. */
IF OBJECT_ID(N'MES.usp_FVN_DeliveryPartKey_Resolve', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve
    @SiteCode nvarchar(30),
    @DeliveryRowId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 55475, N'SiteCode is required.', 1;

    DECLARE @CustomerPartNo nvarchar(100), @CustomerNo nvarchar(30), @CurrentPartNo nvarchar(100);
    SELECT @CustomerPartNo = NULLIF(LTRIM(RTRIM(MAHANG)), N''),
           @CustomerNo = NULLIF(LTRIM(RTRIM(CustomerCode)), N''),
           @CurrentPartNo = NULLIF(LTRIM(RTRIM(PartNo)), N'')
    FROM dbo.FVN_LUUPHIEUGIAOHANG
    WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId;
    IF @@ROWCOUNT = 0 THROW 55476, N'Delivery row not found for SiteCode + DeliveryRowId.', 1;

    CREATE TABLE #Candidates
    (
        StockPartNo nvarchar(100) NOT NULL,
        CatalogNo nvarchar(100) NULL,
        CatalogCount int NOT NULL,
        SourceKind varchar(20) NOT NULL,
        QtyConversion varchar(20) NOT NULL
    );
    IF @CustomerPartNo IS NOT NULL
        INSERT #Candidates (StockPartNo, CatalogNo, CatalogCount, SourceKind, QtyConversion)
        SELECT StockPartNo, CatalogNo, ISNULL(CatalogCount, 0), SourceKind, QtyConversion
        FROM MES.fn_FVN_StockPartCandidates(@SiteCode, @CustomerNo, @CustomerPartNo);

    DECLARE @PartNo nvarchar(100) = NULL, @CatalogNo nvarchar(100) = NULL,
            @PartSource varchar(20) = NULL;
    DECLARE @PartCount int = (SELECT COUNT(DISTINCT StockPartNo) FROM #Candidates);
    DECLARE @CatalogCount int = (SELECT COUNT(DISTINCT CatalogNo) FROM #Candidates WHERE CatalogNo IS NOT NULL);

    IF @CurrentPartNo IS NOT NULL
    BEGIN
        /* A normalized FCC code must identify exactly one raw Inventory Part. Never select the first/minimum on collision. */
        IF (SELECT COUNT(DISTINCT StockPartNo) FROM #Candidates
            WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(StockPartNo)), N'-', N''), N' ', N'')) =
                  UPPER(REPLACE(REPLACE(@CurrentPartNo, N'-', N''), N' ', N''))) = 1
            SELECT @PartNo = MIN(StockPartNo), @PartSource = MIN(SourceKind)
            FROM #Candidates
            WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(StockPartNo)), N'-', N''), N' ', N'')) =
                  UPPER(REPLACE(REPLACE(@CurrentPartNo, N'-', N''), N' ', N''));
        /* If a stored factory PartNo is not in the current allowed set, clear it instead of retaining stale mapping. */
    END
    ELSE IF @PartCount = 1
    BEGIN
        SELECT @PartNo = MIN(StockPartNo), @PartSource = MIN(SourceKind) FROM #Candidates;
    END;

    IF @PartNo IS NOT NULL
    BEGIN
        IF (SELECT COUNT(DISTINCT CatalogNo) FROM #Candidates
            WHERE StockPartNo = @PartNo AND CatalogNo IS NOT NULL) = 1
           AND NOT EXISTS (SELECT 1 FROM #Candidates WHERE StockPartNo = @PartNo AND CatalogCount > 1)
            SELECT @CatalogNo = MIN(CatalogNo) FROM #Candidates WHERE StockPartNo = @PartNo AND CatalogNo IS NOT NULL;
    END
    ELSE IF @CatalogCount = 1
       AND NOT EXISTS (SELECT 1 FROM #Candidates WHERE CatalogCount > 1)
        SELECT @CatalogNo = MIN(CatalogNo) FROM #Candidates WHERE CatalogNo IS NOT NULL;

    IF @CustomerNo IS NULL AND @CustomerPartNo IS NOT NULL
        THROW 55494, N'CustomerCode is required on a delivery row; customer-part mapping must not search across customers.', 1;

    UPDATE u
       SET CustomerPartNo = @CustomerPartNo,
           CustomerCode = @CustomerNo,
           CatalogNo = @CatalogNo,
           PartNo = @PartNo,
           PartSource = @PartSource,
           MaterialLotId = CASE WHEN @PartNo IS NULL OR ISNULL(u.PartNo, N'') <> ISNULL(@PartNo, N'')
                                THEN NULL ELSE u.MaterialLotId END
    FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
    WHERE u.SiteCode = @SiteCode AND u.DeliveryRowId = @DeliveryRowId;
END;
GO

/* Resolve the actual factory PartNo from the delivery LOT(s) in StockTP, not from MAHANG.
   Each token must identify exactly one StockTP PartNo; all tokens on one delivery row must share one factory PartNo.
   MES.FVN_MaterialLot is linked when present but is not required to identify legacy stock PartNo. */
IF OBJECT_ID(N'MES.usp_FVN_DeliveryPartKey_ResolveFromLots', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryPartKey_ResolveFromLots AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_ResolveFromLots
    @SiteCode nvarchar(30),
    @DeliveryRowId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG_Lot', N'U') IS NULL
        THROW 55482, N'Delivery LOT detail table is missing.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
                   WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId)
        THROW 55483, N'Delivery row has LOT text but no parsed LOT detail.', 1;

    /* Resolve factory part from stock LOT first. MES MaterialLot is an optional genealogy link:
       legacy stock may have a valid Part + LOT even before it is linked to MES.FVN_MaterialLot. */
    ;WITH exactStock AS
    (
        SELECT d.DeliveryLotId, s.PART AS PartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
        JOIN dbo.vFVN_STOCKTP AS s ON s.SiteCode = d.SiteCode AND s.LOT = d.LotNo
        WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId
    ),
    prefixStock AS
    (
        SELECT d.DeliveryLotId, s.PART AS PartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
        CROSS APPLY (SELECT CASE WHEN LEN(d.LotNo) >= 20 THEN 20 WHEN LEN(d.LotNo) >= 13 THEN 13 ELSE LEN(d.LotNo) END AS KeyLen) AS k
        JOIN dbo.vFVN_STOCKTP AS s
          ON s.SiteCode = d.SiteCode AND LEFT(s.LOT, k.KeyLen) = LEFT(d.LotNo, k.KeyLen)
        WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId
          AND NOT EXISTS (SELECT 1 FROM exactStock e WHERE e.DeliveryLotId = d.DeliveryLotId)
    ),
    stockMatches AS
    (
        SELECT DeliveryLotId, PartNo FROM exactStock
        UNION ALL
        SELECT DeliveryLotId, PartNo FROM prefixStock
    ),
    stockGrouped AS
    (
        SELECT DeliveryLotId, COUNT(DISTINCT PartNo) AS PartCount, MIN(PartNo) AS PartNo
        FROM stockMatches GROUP BY DeliveryLotId
    ),
    exactMes AS
    (
        SELECT d.DeliveryLotId, m.MaterialLotId, m.PartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
        JOIN MES.FVN_MaterialLot AS m ON m.SiteCode = d.SiteCode AND m.LotNo = d.LotNo
        WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId
    ),
    prefixMes AS
    (
        SELECT d.DeliveryLotId, m.MaterialLotId, m.PartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
        CROSS APPLY (SELECT CASE WHEN LEN(d.LotNo) >= 20 THEN 20 WHEN LEN(d.LotNo) >= 13 THEN 13 ELSE LEN(d.LotNo) END AS KeyLen) AS k
        JOIN MES.FVN_MaterialLot AS m
          ON m.SiteCode = d.SiteCode AND LEFT(m.LotNo, k.KeyLen) = LEFT(d.LotNo, k.KeyLen)
        WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId
          AND NOT EXISTS (SELECT 1 FROM exactMes e WHERE e.DeliveryLotId = d.DeliveryLotId)
    ),
    mesMatches AS
    (
        SELECT DeliveryLotId, MaterialLotId, PartNo FROM exactMes
        UNION ALL
        SELECT DeliveryLotId, MaterialLotId, PartNo FROM prefixMes
    ),
    mesGrouped AS
    (
        SELECT DeliveryLotId, COUNT(DISTINCT MaterialLotId) AS LotMatchCount,
               COUNT(DISTINCT PartNo) AS PartMatchCount,
               MIN(MaterialLotId) AS MaterialLotId, MIN(PartNo) AS PartNo
        FROM mesMatches GROUP BY DeliveryLotId
    ),
    resolved AS
    (
        SELECT d.DeliveryLotId, s.PartCount, s.PartNo AS StockPartNo,
               m.LotMatchCount, m.PartMatchCount, m.MaterialLotId, m.PartNo AS MesPartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
        LEFT JOIN stockGrouped AS s ON s.DeliveryLotId = d.DeliveryLotId
        LEFT JOIN mesGrouped AS m ON m.DeliveryLotId = d.DeliveryLotId
        WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId
    )
    UPDATE d
       SET PartNo = CASE WHEN r.PartCount = 1 THEN r.StockPartNo ELSE NULL END,
           MaterialLotId = CASE WHEN r.PartCount = 1 AND r.LotMatchCount = 1
                                     AND r.PartMatchCount = 1 AND r.MesPartNo = r.StockPartNo
                                THEN r.MaterialLotId ELSE NULL END,
           ResolveStatus = CASE WHEN r.PartCount = 1 AND r.LotMatchCount = 1
                                     AND r.PartMatchCount = 1 AND r.MesPartNo = r.StockPartNo THEN 'RESOLVED'
                               WHEN r.PartCount = 1 THEN 'NO_PART'
                               WHEN r.PartCount > 1 THEN 'AMBIGUOUS'
                               ELSE 'NOT_FOUND' END,
           ResolvedAtUtc = SYSUTCDATETIME()
    FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
    JOIN resolved AS r ON r.DeliveryLotId = d.DeliveryLotId
    WHERE d.SiteCode = @SiteCode AND d.DeliveryRowId = @DeliveryRowId;

    IF EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
               WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId AND PartNo IS NULL)
        THROW 55484, N'One or more delivery LOTs do not identify exactly one factory PartNo in StockTP. Delivery is stopped.', 1;

    IF (SELECT COUNT(DISTINCT PartNo) FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
        WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId) <> 1
        THROW 55485, N'One delivery row contains multiple factory PartNos. Split the delivery line by factory variant.', 1;

    DECLARE @ActualPartNo nvarchar(100);
    SELECT @ActualPartNo = MIN(PartNo)
    FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
    WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId;

    UPDATE dbo.FVN_LUUPHIEUGIAOHANG
       SET PartNo = @ActualPartNo,
           MaterialLotId = CASE WHEN (SELECT COUNT(*) FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
                                      WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId AND ResolveStatus = 'RESOLVED') = 1
                                      AND (SELECT COUNT(*) FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
                                           WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId) = 1
                                THEN (SELECT MIN(MaterialLotId) FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot
                                      WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId AND ResolveStatus = 'RESOLVED')
                                ELSE NULL END
    WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId;
END;
GO

IF OBJECT_ID(N'dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys', N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys;
GO
CREATE TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys
ON dbo.FVN_LUUPHIEUGIAOHANG
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL() > 1 RETURN;
    IF NOT (UPDATE(SiteCode) OR UPDATE(MAHANG) OR UPDATE(CustomerPartNo) OR UPDATE(CustomerCode) OR UPDATE(CatalogNo) OR UPDATE(LOT) OR UPDATE(PartNo)) RETURN;

    DECLARE @SiteCode nvarchar(30), @DeliveryRowId bigint, @Lot nvarchar(500);
    DECLARE rowsToResolve CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.SiteCode, i.DeliveryRowId, ISNULL(i.LOT, N'')
        FROM inserted AS i
        WHERE NULLIF(LTRIM(RTRIM(i.SiteCode)), N'') IS NOT NULL AND i.DeliveryRowId IS NOT NULL;
    OPEN rowsToResolve;
    FETCH NEXT FROM rowsToResolve INTO @SiteCode, @DeliveryRowId, @Lot;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        /* LOT resolver can set the actual factory PartNo from the FCC lot; key resolver then validates it against IFS + MES. */
        IF NULLIF(LTRIM(RTRIM(@Lot)), N'') IS NOT NULL
        BEGIN
            EXEC MES.usp_FVN_DeliveryLot_Resolve @SiteCode = @SiteCode, @DeliveryRowId = @DeliveryRowId, @ReturnWarnings = 0;
            EXEC MES.usp_FVN_DeliveryPartKey_ResolveFromLots @SiteCode = @SiteCode, @DeliveryRowId = @DeliveryRowId;
        END;
        EXEC MES.usp_FVN_DeliveryPartKey_Resolve @SiteCode = @SiteCode, @DeliveryRowId = @DeliveryRowId;

        IF NULLIF(LTRIM(RTRIM(@Lot)), N'') IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
                          WHERE u.SiteCode = @SiteCode AND u.DeliveryRowId = @DeliveryRowId
                            AND NULLIF(LTRIM(RTRIM(u.PartNo)), N'') IS NOT NULL)
            THROW 55486, N'Delivery LOT PartNo is not allowed by the customer-to-Sales-Part mapping. Check IFS/MES mapping and FCC label.', 1;

        IF NULLIF(LTRIM(RTRIM(@Lot)), N'') IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
                      WHERE u.SiteCode = @SiteCode AND u.DeliveryRowId = @DeliveryRowId
                        AND NULLIF(LTRIM(RTRIM(u.CatalogNo)), N'') IS NULL)
            THROW 55487, N'Factory PartNo was identified but Sales Part CatalogNo is missing or ambiguous. Confirm IFS Sales Part mapping before delivery.', 1;
        FETCH NEXT FROM rowsToResolve INTO @SiteCode, @DeliveryRowId, @Lot;
    END;
    CLOSE rowsToResolve;
    DEALLOCATE rowsToResolve;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '106')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('106', N'MES-managed factory variants; FCC-selected PartNo; never guess ambiguous saved delivery keys');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '106';
GO
