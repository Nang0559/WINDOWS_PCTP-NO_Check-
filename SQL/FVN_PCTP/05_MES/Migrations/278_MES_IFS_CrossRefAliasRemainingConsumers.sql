/*
    Migration 278: retarget the Cross Reference consumers that migration 277 left on the parent table.
    Target: FVN_PCTP / SQL Server 2016 (compatibility 130).

    After 277 the parent IFS.FVN_SalesPartCrossReference.CustomerPartNo is NULL whenever a
    (Site, Customer, CatalogNo) pair has several aliases. Modules that read the customer code from
    the parent therefore lose the match. Pair-only checks (no CustomerPartNo) stay on the parent.

    Apply after migration 277. Safe to rerun. No data rows are changed.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58280, 'Migration 278 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPartCrossReferenceAlias', N'U') IS NULL
    THROW 58281, 'Migration 277 (Cross Reference alias table) is required.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '278')
    RETURN;

DECLARE @Parent nvarchar(100) = N'IFS.FVN_SalesPartCrossReference';
DECLARE @Alias  nvarchar(100) = N'IFS.FVN_SalesPartCrossReferenceAlias';
DECLARE @Objects TABLE (ObjectName sysname NOT NULL PRIMARY KEY, Keyword nvarchar(20) NOT NULL);
INSERT @Objects (ObjectName, Keyword)
VALUES
    (N'usp_FVN_DeliveryLot_Resolve',                 N'PROCEDURE'),
    (N'usp_FVN_ProductionOutput_CustomerCandidates', N'PROCEDURE'),
    (N'usp_FVN_ProductionOutputDistribution_Save',   N'PROCEDURE'),
    (N'vw_FVN_DeliveryPartKeyCheck',                 N'VIEW'),
    (N'vw_FVN_PartCodeTriple',                       N'VIEW'),
    (N'vw_FVN_SalesPartCustomerCodes',               N'VIEW'),
    (N'vw_FVN_ProductionLotItemCodeMapAdmin',        N'VIEW'),
    (N'vw_FVN_BomCustomerPartCandidateAudit',        N'VIEW');

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Name sysname, @Keyword nvarchar(20), @Def nvarchar(max), @Message nvarchar(2048);
    DECLARE module_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName, Keyword FROM @Objects ORDER BY ObjectName;
    OPEN module_cursor;
    FETCH NEXT FROM module_cursor INTO @Name, @Keyword;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF OBJECT_ID(N'MES.' + @Name) IS NULL
            PRINT N'278: skipped, not installed: MES.' + @Name;
        ELSE
        BEGIN
            SET @Def = OBJECT_DEFINITION(OBJECT_ID(N'MES.' + @Name));
            IF @Def IS NULL
            BEGIN
                SET @Message = N'278: cannot read the definition of MES.' + @Name;
                THROW 58282, @Message, 1;
            END;

            IF CHARINDEX(@Parent, REPLACE(@Def, @Alias, N'')) > 0
            BEGIN
                SET @Def = REPLACE(REPLACE(@Def, @Alias, @Parent), @Parent, @Alias);

                /* One alias row per customer code: keep CustomerCount counting customers, not codes. */
                IF @Name = N'vw_FVN_SalesPartCustomerCodes'
                    SET @Def = REPLACE(@Def, N'COUNT(*) AS CustomerCount', N'COUNT(DISTINCT g.CustomerNo) AS CustomerCount');

                /* CREATE OR ALTER is stored as "CREATE   X"; normalise before switching to ALTER. */
                SET @Def = REPLACE(@Def, N'CREATE   ', N'CREATE ');
                IF CHARINDEX(N'CREATE OR ALTER ' + @Keyword, @Def) = 0
                BEGIN
                    SET @Def = REPLACE(@Def, N'CREATE ' + @Keyword, N'ALTER ' + @Keyword);
                    IF CHARINDEX(N'ALTER ' + @Keyword, @Def) = 0
                    BEGIN
                        SET @Message = N'278: unrecognised module header: MES.' + @Name;
                        THROW 58283, @Message, 1;
                    END;
                END;
                EXEC sys.sp_executesql @Def;
            END;
        END;
        FETCH NEXT FROM module_cursor INTO @Name, @Keyword;
    END;
    CLOSE module_cursor;
    DEALLOCATE module_cursor;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('278', N'IFS Cross Reference alias: retarget remaining customer-code consumers');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Review list: modules that still name the parent table. Expected: pair-only checks. */
SELECT OBJECT_SCHEMA_NAME(m.object_id) AS SchemaName, OBJECT_NAME(m.object_id) AS ModuleName
FROM sys.sql_modules AS m
WHERE CHARINDEX(N'IFS.FVN_SalesPartCrossReference',
                REPLACE(m.definition, N'IFS.FVN_SalesPartCrossReferenceAlias', N'')) > 0
ORDER BY SchemaName, ModuleName;
GO
