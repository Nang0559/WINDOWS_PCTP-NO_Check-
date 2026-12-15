/*
 Migration 179: one customer code -> several Sales Parts (1 mã khách : N mã bán), managed in PC-TP, never written back to IFS.

 Why: IFS Sales Part Cross Reference is keyed (Site, Customer, CatalogNo) and IFS refuses a second Sales Part for the same customer
 code. Example (customer 100001):
     IFS row 1   customer code 28130-KWW-7403        -> Sales Part 28130-KWW-7403        -> Inventory 28130-KWW-7403
     IFS row 2   customer code 28130-KWW-7403-HTVG   -> Sales Part 28130-KWW-7403-HTVG   -> Inventory 28130-KWW-7403-HTVG
 PC-TP must also accept customer code 28130-KWW-7403 for Sales Part 28130-KWW-7403-HTVG, so one customer code has two Sales Parts.

 What already worked (177): IFS mirrors stay read-only, IFS sync only MERGEs IFS.* (it never touches MES.FVN_SalesPartCrossRefOverride),
 and the delivery gate MES.fn_FVN_StockPartCandidates -> MES.fn_FVN_DeliveryPartCheck returns one candidate factory part per Sales Part and
 the FCC label picks among them (never TOP 1). So an override survives every re-sync.
 What blocked it: MES.usp_FVN_SalesPartCrossRefOverride_Set threw 59347 when IFS maps the same customer code (ignoring - and spaces) to a
 different Sales Part of that customer.

 1. MES.usp_FVN_SalesPartCrossRefOverride_Set is altered: the 59347 rule is removed. It is replaced by 59355, which only refuses an ALLOW that
    IFS already gives (same customer + same Sales Part + same code ignoring - and spaces), because that row would be redundant.
    All other validations (59340-59346, 59348) are unchanged.
 2. MES.vw_FVN_SalesPartCrossReferenceAdmin (new): the 177 effective view + CatalogCountForKey = number of distinct Sales Parts that are
    effective for the same (Site, Customer, normalised customer code). The admin screen shows it and numbers the rows (STT).
    The 177 effective / runtime views are NOT changed, so the delivery gate behaves exactly as before for every existing code.
 Not changed: FK_FVN_LUU_CrossRef (migration 100) still needs the (Customer, CatalogNo) pair to exist in IFS; the screen keeps its warning.
 Apply after 177, in FVN_PCTP. SQL Server 2016 SP1+. Rollback: Rollback/179_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 59360, 'Migration 179 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59361, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '177')
    THROW 59362, 'Migration 177 must be applied before 179.', 1;
IF OBJECT_ID(N'MES.vw_FVN_SalesPartCrossReferenceEffective', N'V') IS NULL
    THROW 59363, 'MES.vw_FVN_SalesPartCrossReferenceEffective is missing (migration 177).', 1;
IF OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Set', N'P') IS NULL
    THROW 59364, 'MES.usp_FVN_SalesPartCrossRefOverride_Set is missing (migration 177).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '179')
    RETURN;   /* same batch as the work below: RETURN must skip it (a GO here would let the next batch run again) */

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. write procedure without the 1-code-1-Sales-Part rule */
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
        DECLARE @IfsExact bit = CASE WHEN EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference
            WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
              AND ISNULL(CustomerPartNo, N'''') = @CustomerPartNo) THEN 1 ELSE 0 END;

        IF @OverrideAction = ''ALLOW''
        BEGIN
            IF OBJECT_ID(N''IFS.FVN_Customer'', N''U'') IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo = @CustomerNo)
                THROW 59344, ''Customer is not an IFS customer.'', 1;
            IF NOT EXISTS (SELECT 1 FROM MES.vw_FVN_SalesPartRuntime WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo)
                THROW 59345, ''The Sales Part is not usable in PC-TP (missing, blocked or retired). Fix the Sales Part first.'', 1;
            IF @IfsExact = 1
                THROW 59346, ''IFS already lists this customer code for the Sales Part; an ALLOW override is not needed.'', 1;
            IF EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference
                       WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
                         AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(CustomerPartNo, N''''))), N''-'', N''''), N'' '', N'''')) = @Key)
                THROW 59355, ''IFS already lists this customer code (ignoring - and spaces) for the Sales Part; an ALLOW override is not needed.'', 1;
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

    /* ---------------------------------------------------------------- 2. admin view with the number of Sales Parts per customer code */
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartCrossReferenceAdmin', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartCrossReferenceAdmin;

    EXEC(N'
    CREATE VIEW MES.vw_FVN_SalesPartCrossReferenceAdmin
    AS
    /* 177 effective view + how many distinct Sales Parts PC-TP currently accepts for the same customer code.
       CatalogCountForKey > 1 means this customer code is a 1 : N mapping (allowed in PC-TP, not in IFS). */
    WITH eff AS
    (
        SELECT SiteCode, CustomerNo, CustomerPartKey, CatalogNo
        FROM MES.vw_FVN_SalesPartCrossReferenceEffective
        WHERE IsEffective = 1
        GROUP BY SiteCode, CustomerNo, CustomerPartKey, CatalogNo
    ),
    cnt AS
    (
        SELECT SiteCode, CustomerNo, CustomerPartKey, COUNT(*) AS CatalogCountForKey
        FROM eff
        GROUP BY SiteCode, CustomerNo, CustomerPartKey
    )
    SELECT e.SiteCode, e.CustomerNo, e.CatalogNo, e.CustomerPartNo, e.CustomerPartKey, e.InventoryPartNo, e.CustomerUnitMeas,
           e.ConvFactor, e.InvertedConvFactor, e.Description, e.IfsPresent, e.IfsPairPresent, e.IfsSyncedAtUtc,
           e.OverrideAction, e.OverrideReason, e.OverrideBy, e.OverrideAtUtc, e.IsEffective, e.SourceCode,
           CONVERT(int, ISNULL(c.CatalogCountForKey, 0)) AS CatalogCountForKey
    FROM MES.vw_FVN_SalesPartCrossReferenceEffective AS e
    LEFT JOIN cnt AS c
           ON c.SiteCode = e.SiteCode AND c.CustomerNo = e.CustomerNo AND c.CustomerPartKey = e.CustomerPartKey;');

    /* ---------------------------------------------------------------- 3. post-checks */
    IF CHARINDEX(N'THROW 59347', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Set', N'P'))) > 0
        THROW 59365, 'MES.usp_FVN_SalesPartCrossRefOverride_Set still contains the 59347 rule.', 1;
    IF COL_LENGTH(N'MES.vw_FVN_SalesPartCrossReferenceAdmin', N'CatalogCountForKey') IS NULL
        THROW 59366, 'MES.vw_FVN_SalesPartCrossReferenceAdmin was not created.', 1;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('179', N'One customer code can map to several Sales Parts in PC-TP (override rule 59347 removed, admin view with CatalogCountForKey)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '179';
GO
