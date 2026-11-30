/*
 Migration 092: the PCTP customer setup belongs to a SITE.

 IFS customers (IFS.FVN_Customer) stay company-wide master data, but WHICH customers a Site delivers to, their display name and
 their delivery profile (CustomerTableConfig key) are decided per Site: every Site has the customer function.
   MES.FVN_CustomerMap          PK (SiteCode, CustomerNo)  (089: PK CustomerNo)
   MES.vFVN_CustomerSetup       one row per (active Site x IFS customer) + orphan map rows
   MES.usp_FVN_CustomerMap_Save @SiteCode added; a delivery profile is unique per Site, not globally
 Existing 089 rows are copied to EVERY active Site so behaviour does not change on the day of the migration; each Site can then
 deactivate / change its own rows. Apply after 089 (and 091). Re-runnable.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_CustomerMap', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_Customer', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 092 must run in FVN_PCTP after migration 089. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

IF COL_LENGTH(N'MES.FVN_CustomerMap', N'SiteCode') IS NULL
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC(N'ALTER TABLE MES.FVN_CustomerMap ADD SiteCode nvarchar(30) NULL;');

        -- 1. drop the old PK (CustomerNo) FIRST: copying one 089 row to several Sites repeats the CustomerNo
        DECLARE @pk sysname = (SELECT name FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(N'MES.FVN_CustomerMap') AND type = 'PK');
        DECLARE @dropPk nvarchar(400) = N'ALTER TABLE MES.FVN_CustomerMap DROP CONSTRAINT ' + QUOTENAME(@pk);   -- EXEC() cannot call functions inline
        IF @pk IS NOT NULL EXEC(@dropPk);

        -- 2. copy every 089 row to every active Site, then drop the site-less originals
        EXEC(N'
        INSERT MES.FVN_CustomerMap (SiteCode, CustomerNo, ConfigKey, ShortName, IsActive, CreatedBy, CreatedAtUtc, UpdatedBy, UpdatedAtUtc)
        SELECT s.SiteCode, m.CustomerNo, m.ConfigKey, m.ShortName, m.IsActive, m.CreatedBy, m.CreatedAtUtc, m.UpdatedBy, m.UpdatedAtUtc
        FROM MES.FVN_CustomerMap m CROSS JOIN dbo.FVN_PCTPSite s
        WHERE m.SiteCode IS NULL AND s.IsActive = 1;');
        EXEC(N'DELETE MES.FVN_CustomerMap WHERE SiteCode IS NULL;');

        -- 3. new key
        EXEC(N'ALTER TABLE MES.FVN_CustomerMap ALTER COLUMN SiteCode nvarchar(30) NOT NULL;');
        EXEC(N'ALTER TABLE MES.FVN_CustomerMap ADD CONSTRAINT PK_MES_FVN_CustomerMap PRIMARY KEY (SiteCode, CustomerNo);');
        EXEC(N'ALTER TABLE MES.FVN_CustomerMap ADD CONSTRAINT FK_MES_FVN_CustomerMap_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite (SiteCode);');
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        DECLARE @msg nvarchar(2000) = ERROR_MESSAGE();
        RAISERROR(N'Migration 092 failed and was rolled back (nothing changed): %s', 16, 1, @msg);
        SET NOEXEC ON;   -- skip the remaining batches instead of piling up follow-up errors
    END CATCH
END
GO

IF OBJECT_ID(N'MES.vFVN_CustomerSetup', N'V') IS NOT NULL DROP VIEW MES.vFVN_CustomerSetup;
GO
CREATE VIEW MES.vFVN_CustomerSetup
AS
/* One row per (active Site x IFS customer) with that Site's map; map rows whose IFS customer is gone are listed with ExistsInIfs = 0. */
SELECT s.SiteCode,
       c.CustomerNo, c.CustomerName,
       COALESCE(NULLIF(m.ShortName, N''), c.CustomerName) AS DisplayName,
       c.Country, c.CustomerCategory, c.AssociationNo, c.CreationDate,
       CONVERT(bit, CASE WHEN c.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS ExistsInIfs,
       m.ConfigKey,
       CONVERT(bit, CASE WHEN m.CustomerNo IS NULL THEN 0 ELSE 1 END) AS IsMapped,
       CONVERT(bit, ISNULL(m.IsActive, 0)) AS MapIsActive,
       CONVERT(bit, CASE WHEN m.ConfigKey IS NULL THEN 0 ELSE 1 END) AS HasDeliveryProfile,
       c.SyncedAtUtc
FROM dbo.FVN_PCTPSite AS s
CROSS JOIN IFS.FVN_Customer AS c
LEFT JOIN MES.FVN_CustomerMap AS m ON m.SiteCode = s.SiteCode AND m.CustomerNo = c.CustomerNo
WHERE s.IsActive = 1
UNION ALL
SELECT m.SiteCode, m.CustomerNo, NULL, m.ShortName, NULL, NULL, NULL, NULL,
       CONVERT(bit, 0), m.ConfigKey, CONVERT(bit, 1), CONVERT(bit, m.IsActive),
       CONVERT(bit, CASE WHEN m.ConfigKey IS NULL THEN 0 ELSE 1 END), NULL
FROM MES.FVN_CustomerMap AS m
WHERE NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer AS c WHERE c.CustomerNo = m.CustomerNo);
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerMap_Save', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_CustomerMap_Save;   -- 089 signature has no @SiteCode
GO
CREATE PROCEDURE MES.usp_FVN_CustomerMap_Save
    @SiteCode   nvarchar(30),
    @CustomerNo nvarchar(30),
    @ConfigKey  nvarchar(30) = NULL,
    @ShortName  nvarchar(60) = NULL,
    @IsActive   bit = 1,
    @ActorCode  nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode   = LTRIM(RTRIM(ISNULL(@SiteCode, N'')));
    SET @CustomerNo = LTRIM(RTRIM(ISNULL(@CustomerNo, N'')));
    SET @ConfigKey  = NULLIF(LTRIM(RTRIM(ISNULL(@ConfigKey, N''))), N'');
    SET @ShortName  = NULLIF(LTRIM(RTRIM(ISNULL(@ShortName, N''))), N'');
    SET @IsActive   = ISNULL(@IsActive, 1);
    IF @SiteCode = N'' THROW 57730, 'SiteCode is required.', 1;
    IF @CustomerNo = N'' THROW 57720, 'CustomerNo is required.', 1;
    IF NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode, N''))), N'') IS NULL THROW 57721, 'ActorCode is required.', 1;
    SELECT @SiteCode = SiteCode FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1;   -- canonical casing
    IF @@ROWCOUNT = 0 THROW 57731, 'Site must reference an active PCTP site.', 1;

    IF @IsActive = 1 AND NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo = @CustomerNo AND IsPresentInIfs = 1)
        THROW 57722, 'Khách hàng này chưa có trong IFS.FVN_Customer. Đồng bộ CUSTOMER từ IFS trước.', 1;
    /* One delivery profile belongs to exactly one customer WITHIN a Site (another Site may use it for its own customer). */
    IF @ConfigKey IS NOT NULL AND @IsActive = 1
       AND EXISTS (SELECT 1 FROM MES.FVN_CustomerMap WHERE SiteCode = @SiteCode AND ConfigKey = @ConfigKey AND IsActive = 1 AND CustomerNo <> @CustomerNo)
        THROW 57723, 'Delivery profile này đang được gán cho khách hàng khác trong Site này.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE MES.FVN_CustomerMap WITH (UPDLOCK, HOLDLOCK)
           SET ConfigKey = @ConfigKey, ShortName = @ShortName, IsActive = @IsActive,
               UpdatedBy = @ActorCode, UpdatedAtUtc = SYSUTCDATETIME()
         WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo;
        IF @@ROWCOUNT = 0
            INSERT MES.FVN_CustomerMap (SiteCode, CustomerNo, ConfigKey, ShortName, IsActive, CreatedBy)
            VALUES (@SiteCode, @CustomerNo, @ConfigKey, @ShortName, @IsActive, @ActorCode);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '092')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('092', N'Customer map per Site');
GO
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '092';
GO
SET NOEXEC OFF;
GO
