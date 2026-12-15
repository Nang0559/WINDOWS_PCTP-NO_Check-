/*
 Rollback of migration 179: drops the admin view and puts the 177 write rule back (59347: one customer code = one Sales Part per customer).
 PC-TP overrides that map one customer code to a second Sales Part STAY in MES.FVN_SalesPartCrossRefOverride and keep working in the
 delivery gate (the gate reads the 177 views, which 179 did not change); only NEW ones are refused again. Run in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59367, 'Rollback 179 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '179') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartCrossReferenceAdmin', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartCrossReferenceAdmin;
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
                       WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND IsPresentInIfs = 1
                         AND CatalogNo <> @CatalogNo
                         AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(CustomerPartNo)), N''-'', N''''), N'' '', N'''')) = @Key)
                THROW 59347, ''IFS maps the same customer code (ignoring - and spaces) to a different Sales Part for this customer; block that row first or use another code.'', 1;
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
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '179';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
