/*
    Migration 280: IFS.usp_ApplySyncBatch must treat CUSTOMER_PART_NO as part of the staging key
    of SALES_PART_CROSS_REF.
    Target: FVN_PCTP / SQL Server 2016 (compatibility 130).

    277 changed only IFS.usp_ApplySalesPartBatch. The core apply procedure runs first and still grouped
    every entity without the customer code, so several aliases of one CatalogNo raised 51201.
    Apply after 279. Safe to rerun. No data rows are changed.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58300, 'Migration 280 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '279')
    THROW 58301, 'Migration 279 must be applied before 280.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '280')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'IFS.usp_ApplySyncBatch', N'P'));
    DECLARE @Old nvarchar(200) = N'GROUP BY EntityName,SiteCode,PartNo,EngChgLevel,BomTypeDb,AlternativeNo,LineItemNo';
    IF @Def IS NULL
        THROW 58302, 'Cannot read IFS.usp_ApplySyncBatch.', 1;
    IF CHARINDEX(@Old, @Def) = 0
        THROW 58303, 'Duplicate-key guard of IFS.usp_ApplySyncBatch not found; inspect the procedure.', 1;

    IF CHARINDEX(N'$.CUSTOMER_PART_NO', @Def) = 0
    BEGIN
        SET @Def = REPLACE(@Def, @Old, @Old
            + N',CASE WHEN EntityName=''SALES_PART_CROSS_REF'' THEN LTRIM(RTRIM(JSON_VALUE(PayloadJson,''$.CUSTOMER_PART_NO''))) END');
        SET @Def = REPLACE(@Def, N'CREATE   ', N'CREATE ');
        IF CHARINDEX(N'CREATE OR ALTER PROC', @Def) = 0
        BEGIN
            SET @Def = REPLACE(@Def, N'CREATE PROC', N'ALTER PROC');
            IF CHARINDEX(N'ALTER PROC', @Def) = 0
                THROW 58304, 'Unrecognised header of IFS.usp_ApplySyncBatch.', 1;
        END;
        EXEC sys.sp_executesql @Def;
    END;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('280', N'IFS core apply duplicate guard includes the Cross Reference customer code');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '280';
GO
