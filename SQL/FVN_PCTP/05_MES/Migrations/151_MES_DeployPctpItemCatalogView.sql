/*
 Migration 151: deploy the PCTP item catalog compatibility view used by delivery lookups.
 Requires migration 014, which creates dbo.vFVN_PCTP_Part from IFS-backed part identity.
 This is a PCTP read-only compatibility view; it does not recreate or depend on B20Item.
 Run in FVN_PCTP. Safe to rerun: CREATE OR ALTER VIEW and guarded migration marker.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP'
    THROW 51510, 'Migration 151 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 51511, 'MES.FVN_SchemaMigration is missing. Apply MES base migrations first.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '014')
    THROW 51512, 'Migration 014 must be applied before 151.', 1;
IF OBJECT_ID(N'dbo.vFVN_PCTP_Part', N'V') IS NULL
    THROW 51513, 'dbo.vFVN_PCTP_Part is missing. Re-run migration 014 first.', 1;
GO

CREATE OR ALTER VIEW dbo.vFVN_PCTP_ItemCatalog
AS
SELECT
    p.LegacyB20ItemId AS Id,
    p.PartNo          AS Code,
    p.Description     AS Name,
    p.ModelCode       AS Model,
    p.UnitMeas        AS UnitMeas,
    p.DefaultPackageQty AS MinCloseQty,
    p.SiteCode        AS SiteCode
FROM dbo.vFVN_PCTP_Part AS p;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '151')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('151', N'Deploy IFS-backed PCTP item catalog compatibility view');
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '151';
GO
