/*
    Migration 279: conversion factor of MES customer-code overrides when a pair has several IFS aliases.
    Target: FVN_PCTP / SQL Server 2016 (compatibility 130).

    Since 277 the parent row has NULL factors for multi-alias pairs, and the 177 effective view turned
    that NULL into 1. The view now reads the aliases; conflicting factors fail closed.
    Apply after 278. Safe to rerun. No data rows are changed.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58290, 'Migration 279 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '278')
    THROW 58291, 'Migration 278 must be applied before 279.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '180')
    THROW 58292, 'Migration 180 must be applied before 279.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '279')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    EXEC(N'
    ALTER VIEW MES.vw_FVN_SalesPartCrossReferenceEffective
    AS
    /* One row per (Site, Customer, CatalogNo, CustomerPartNo) known to IFS (current or retired) or to a MES override.
       A MES-only code takes the conversion factor shared by the current IFS aliases of the pair (1 when there is none).
       Aliases with different factors make a MES ALLOW row ineffective (SourceCode = MES_CONFLICT). */
    SELECT k.SiteCode, k.CustomerNo, k.CatalogNo, k.CustomerPartNo,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(k.CustomerPartNo)), N''-'', N''''), N'' '', N'''')) AS CustomerPartKey,
           sp.InventoryPartNo,
           x.CustomerUnitMeas,
           CONVERT(decimal(24,10), CASE WHEN x.CatalogNo IS NOT NULL THEN x.ConvFactor
                WHEN f.MinConv <> f.MaxConv OR f.MinInv <> f.MaxInv THEN NULL
                ELSE ISNULL(f.MinConv, 1) END) AS ConvFactor,
           CONVERT(decimal(24,10), CASE WHEN x.CatalogNo IS NOT NULL THEN x.InvertedConvFactor
                WHEN f.MinConv <> f.MaxConv OR f.MinInv <> f.MaxInv THEN NULL
                ELSE ISNULL(f.MinInv, 1) END) AS InvertedConvFactor,
           x.Description,
           CONVERT(bit, CASE WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS IfsPresent,
           CONVERT(bit, CASE WHEN pr.CatalogNo IS NOT NULL THEN 1 ELSE 0 END) AS IfsPairPresent,
           x.SyncedAtUtc AS IfsSyncedAtUtc,
           o.OverrideAction, o.Reason AS OverrideReason, o.UpdatedBy AS OverrideBy, o.UpdatedAtUtc AS OverrideAtUtc,
           CONVERT(bit, CASE WHEN o.OverrideAction = ''ALLOW'' AND x.CatalogNo IS NULL
                                  AND (f.MinConv <> f.MaxConv OR f.MinInv <> f.MaxInv) THEN 0
                             WHEN o.OverrideAction = ''ALLOW'' THEN 1
                             WHEN o.OverrideAction = ''BLOCK'' THEN 0
                             WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN 1
                             ELSE 0 END) AS IsEffective,
           CONVERT(varchar(12), CASE WHEN o.OverrideAction = ''ALLOW'' AND x.CatalogNo IS NULL
                                          AND (f.MinConv <> f.MaxConv OR f.MinInv <> f.MaxInv) THEN ''MES_CONFLICT''
                                     WHEN o.OverrideAction = ''ALLOW'' THEN ''MES_ALLOW''
                                     WHEN o.OverrideAction = ''BLOCK'' THEN ''MES_BLOCK''
                                     WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN ''IFS''
                                     ELSE ''IFS_RETIRED'' END) AS SourceCode
    FROM (SELECT SiteCode, CustomerNo, CatalogNo, CustomerPartNo FROM IFS.FVN_SalesPartCrossReferenceAlias
          UNION
          SELECT SiteCode, CustomerNo, CatalogNo, CustomerPartNo FROM MES.FVN_SalesPartCrossRefOverride) AS k
    LEFT JOIN IFS.FVN_SalesPartCrossReferenceAlias AS x
           ON x.SiteCode = k.SiteCode AND x.CustomerNo = k.CustomerNo AND x.CatalogNo = k.CatalogNo
          AND x.CustomerPartNo = k.CustomerPartNo
    OUTER APPLY (SELECT MIN(ISNULL(a.ConvFactor, 1)) AS MinConv, MAX(ISNULL(a.ConvFactor, 1)) AS MaxConv,
                        MIN(ISNULL(a.InvertedConvFactor, 1)) AS MinInv, MAX(ISNULL(a.InvertedConvFactor, 1)) AS MaxInv
                 FROM IFS.FVN_SalesPartCrossReferenceAlias AS a
                 WHERE a.SiteCode = k.SiteCode AND a.CustomerNo = k.CustomerNo AND a.CatalogNo = k.CatalogNo
                   AND a.IsPresentInIfs = 1) AS f
    LEFT JOIN MES.FVN_SalesPartCrossRefOverride AS o
           ON o.SiteCode = k.SiteCode AND o.CustomerNo = k.CustomerNo AND o.CatalogNo = k.CatalogNo AND o.CustomerPartNo = k.CustomerPartNo
    LEFT JOIN IFS.FVN_SalesPartCrossReference AS pr
           ON pr.SiteCode = k.SiteCode AND pr.CustomerNo = k.CustomerNo AND pr.CatalogNo = k.CatalogNo AND pr.IsPresentInIfs = 1
    LEFT JOIN MES.vw_FVN_SalesPartEffective AS sp
           ON sp.SiteCode = k.SiteCode AND sp.CatalogNo = k.CatalogNo;');

    EXEC(N'
    ALTER PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Set
        @SiteCode nvarchar(30), @CustomerNo nvarchar(30), @CatalogNo nvarchar(100), @CustomerPartNo nvarchar(100),
        @OverrideAction varchar(5), @Reason nvarchar(400), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @CustomerNo = LTRIM(RTRIM(@CustomerNo)); SET @CatalogNo = LTRIM(RTRIM(@CatalogNo));
        SET @CustomerPartNo = LTRIM(RTRIM(@CustomerPartNo)); SET @Reason = LTRIM(RTRIM(@Reason)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF @OverrideAction NOT IN (''ALLOW'', ''BLOCK'') THROW 59340, ''OverrideAction must be ALLOW or BLOCK.'', 1;
        IF ISNULL(@SiteCode, N'''') = N'''' OR ISNULL(@CustomerNo, N'''') = N'''' OR ISNULL(@CatalogNo, N'''') = N'''' OR ISNULL(@CustomerPartNo, N'''') = N''''
            THROW 59341, ''Site, customer, CatalogNo and customer part are required.'', 1;
        IF ISNULL(@Reason, N'''') = N'''' THROW 59342, ''A reason is required for a MES override.'', 1;
        IF ISNULL(@Actor, N'''') = N'''' THROW 59343, ''Actor is required.'', 1;

        DECLARE @Key nvarchar(100) = UPPER(REPLACE(REPLACE(@CustomerPartNo, N''-'', N''''), N'' '', N''''));
        DECLARE @IfsExact bit = CASE WHEN EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReferenceAlias
            WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
              AND ISNULL(CustomerPartNo, N'''') = @CustomerPartNo) THEN 1 ELSE 0 END;

        IF @OverrideAction = ''ALLOW''
        BEGIN
            IF OBJECT_ID(N''IFS.FVN_Customer'', N''U'') IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo = @CustomerNo)
                THROW 59344, ''Customer is not an IFS customer.'', 1;

            /* 180: IFS already lists this customer code (ignoring - and spaces) for the Sales Part.
               An ALLOW override would be redundant, BUT if PC-TP had BLOCKed that IFS row, ALLOW means "open it again":
               the BLOCK is lifted (row goes back to IFS) and the change is audited. Without a BLOCK there is nothing to do (59346). */
            IF EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReferenceAlias
                       WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
                         AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(CustomerPartNo, N''''))), N''-'', N''''), N'' '', N'''')) = @Key)
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM MES.FVN_SalesPartCrossRefOverride
                               WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND OverrideAction = ''BLOCK''
                                 AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(CustomerPartNo)), N''-'', N''''), N'' '', N'''')) = @Key)
                    THROW 59346, ''IFS already lists this customer code for the Sales Part and PC-TP does not block it; an ALLOW override is not needed.'', 1;
                BEGIN TRY
                    BEGIN TRANSACTION;
                    DECLARE @Lifted TABLE (CustomerPartNo nvarchar(100), Reason nvarchar(400));
                    DELETE MES.FVN_SalesPartCrossRefOverride
                    OUTPUT deleted.CustomerPartNo, deleted.Reason INTO @Lifted
                    WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND OverrideAction = ''BLOCK''
                      AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(CustomerPartNo)), N''-'', N''''), N'' '', N'''')) = @Key;
                    INSERT MES.FVN_SalesPartCrossRefOverrideAudit(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, ChangeType, OverrideAction, Reason, ChangedBy)
                    SELECT @SiteCode, @CustomerNo, @CatalogNo, l.CustomerPartNo, ''REMOVE'', ''BLOCK'',
                           LEFT(N''Mo lai (ALLOW): '' + @Reason + N'' | BLOCK cu: '' + ISNULL(l.Reason, N''''), 400), @Actor
                    FROM @Lifted AS l;
                    COMMIT TRANSACTION;
                END TRY
                BEGIN CATCH
                    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                    THROW;
                END CATCH;
                RETURN;
            END;

            IF NOT EXISTS (SELECT 1 FROM MES.vw_FVN_SalesPartRuntime WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo)
                THROW 59345, ''The Sales Part is not usable in PC-TP (missing, blocked or retired). Fix the Sales Part first.'', 1;

            /* 279: a new customer code borrows its unit conversion from the IFS aliases of the same pair.
               When those aliases disagree there is no safe factor, so the override is refused. */
            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReferenceAlias
                           WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND CustomerPartNo = @CustomerPartNo)
               AND EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReferenceAlias
                           WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
                           HAVING MIN(ISNULL(ConvFactor, 1)) <> MAX(ISNULL(ConvFactor, 1))
                               OR MIN(ISNULL(InvertedConvFactor, 1)) <> MAX(ISNULL(InvertedConvFactor, 1)))
                THROW 59356, ''IFS customer codes of this Sales Part use different conversion factors; add the code in IFS with its own factor.'', 1;
        END
        ELSE
        BEGIN
            IF @IfsExact = 0 THROW 59348, ''IFS does not list this customer code for the Sales Part; there is nothing to block.'', 1;
        END;

        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE MES.FVN_SalesPartCrossRefOverride
               SET OverrideAction = @OverrideAction, Reason = @Reason, UpdatedBy = @Actor, UpdatedAtUtc = SYSUTCDATETIME()
             WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND CustomerPartNo = @CustomerPartNo;
            IF @@ROWCOUNT = 0
                INSERT MES.FVN_SalesPartCrossRefOverride(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, OverrideAction, Reason, CreatedBy, UpdatedBy)
                VALUES (@SiteCode, @CustomerNo, @CatalogNo, @CustomerPartNo, @OverrideAction, @Reason, @Actor, @Actor);
            INSERT MES.FVN_SalesPartCrossRefOverrideAudit(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, ChangeType, OverrideAction, Reason, ChangedBy)
            VALUES (@SiteCode, @CustomerNo, @CatalogNo, @CustomerPartNo, ''SET'', @OverrideAction, @Reason, @Actor);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('279', N'IFS alias conversion factor for MES customer-code overrides (conflicts fail closed)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Existing MES ALLOW rows that are now ineffective because the IFS factors disagree. */
SELECT SiteCode, CustomerNo, CatalogNo, CustomerPartNo, OverrideReason
FROM MES.vw_FVN_SalesPartCrossReferenceEffective
WHERE SourceCode = 'MES_CONFLICT';
GO
