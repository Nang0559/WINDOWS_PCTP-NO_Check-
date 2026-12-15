/*
 Migration 180: ALLOW can re-open a customer code that PC-TP BLOCKed, and a customer code stays PC-TP-owned across every IFS re-sync.

 Symptom: customer 100001, customer code 28130-KWW-7403-HTVG -> Sales Part 28130-KWW-7403-HTVG is an IFS row. PC-TP set BLOCK on it
 (source MES_BLOCK, "PC-TP dung" unticked). Choosing ALLOW afterwards failed with 59346 "IFS already lists this customer code for the Sales
 Part; an ALLOW override is not needed", so the row could not be opened again; the delivery screen then said the customer code has no
 IFS Cross Reference / Sales Part.
 Cause: MES.usp_FVN_SalesPartCrossRefOverride_Set rejected every ALLOW when IFS lists the same row, without looking at an existing BLOCK.

 Fix (only this procedure is altered; tables, views, delivery gate and IFS sync are untouched):
  - ALLOW on a row IFS already lists + an existing PC-TP BLOCK for it (customer code compared ignoring - and spaces, case) -> the BLOCK is
    deleted (row goes back to the IFS value, SourceCode = IFS) and the change is written to MES.FVN_SalesPartCrossRefOverrideAudit
    (ChangeType REMOVE, OverrideAction BLOCK, Reason = new reason + old BLOCK reason). Same result as the button "BO DIEU CHINH".
  - ALLOW on a row IFS lists and PC-TP does not block -> still 59346 (nothing to do). 59355 is no longer thrown (it is covered by 59346).
  - ALLOW of a customer code IFS does not list (one customer code -> several Sales Parts, migration 179) and BLOCK are unchanged.

 PC-TP vs IFS independence (unchanged, verified by tests): the PC-TP definition lives only in MES.FVN_SalesPartCrossRefOverride
 (key Site + Customer + CatalogNo + CustomerPartNo, ALLOW / BLOCK). IFS sync only MERGEs IFS.FVN_SalesPartCrossReference, so a re-sync can
 neither delete nor overwrite a PC-TP row, and an IFS row that PC-TP BLOCKed stays blocked until PC-TP lifts it.
 Apply after 179, in FVN_PCTP. Rollback: Rollback/180_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 59370, 'Migration 180 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59371, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '179')
    THROW 59372, 'Migration 179 must be applied before 180.', 1;
IF OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Set', N'P') IS NULL
    THROW 59373, 'MES.usp_FVN_SalesPartCrossRefOverride_Set is missing (migration 177).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '180')
    RETURN;   /* same batch as the work below: RETURN must skip it (a GO here would let the next batch run again) */

BEGIN TRY
    BEGIN TRANSACTION;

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

            /* 180: IFS already lists this customer code (ignoring - and spaces) for the Sales Part.
               An ALLOW override would be redundant, BUT if PC-TP had BLOCKed that IFS row, ALLOW means "open it again":
               the BLOCK is lifted (row goes back to IFS) and the change is audited. Without a BLOCK there is nothing to do (59346). */
            IF EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference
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

    IF CHARINDEX(N'Mo lai (ALLOW)', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Set', N'P'))) = 0
        THROW 59374, 'MES.usp_FVN_SalesPartCrossRefOverride_Set was not updated by migration 180.', 1;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('180', N'ALLOW on an IFS customer code lifts a PC-TP BLOCK (audited); PC-TP overrides stay independent of IFS sync');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '180';
GO
