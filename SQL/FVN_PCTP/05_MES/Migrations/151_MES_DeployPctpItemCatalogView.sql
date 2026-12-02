/*
Migration 151: deploy dbo.vFVN_PCTP_ItemCatalog for delivery lookups.
Requires migration 014 and dbo.vFVN_PCTP_Part.
Compatible with SQL Server versions that do not support CREATE OR ALTER VIEW.
Run in FVN_PCTP. Safe to rerun.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 51510, N'Migration 151 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 51511, N'Thiếu MES.FVN_SchemaMigration. Hãy chạy MES base migrations trước.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '014')
    THROW 51512, N'Phải chạy migration 014 trước migration 151.', 1;
IF OBJECT_ID(N'dbo.vFVN_PCTP_Part', N'V') IS NULL
    THROW 51513, N'Thiếu dbo.vFVN_PCTP_Part. Hãy kiểm tra migration 014.', 1;
IF OBJECT_ID(N'dbo.vFVN_PCTP_ItemCatalog') IS NOT NULL
   AND OBJECT_ID(N'dbo.vFVN_PCTP_ItemCatalog', N'V') IS NULL
    THROW 51514, N'dbo.vFVN_PCTP_ItemCatalog đã tồn tại nhưng không phải VIEW.', 1;
GO

/*
CREATE VIEW / ALTER VIEW must be the first statement in its batch.
Execute the DDL as its own dynamic batch; avoid CREATE OR ALTER for older SQL Server.
*/
DECLARE @ViewSql nvarchar(max) =
N'SELECT
    p.LegacyB20ItemId AS Id,
    p.PartNo          AS Code,
    p.Description     AS Name,
    p.ModelCode       AS Model,
    p.UnitMeas        AS UnitMeas,
    p.DefaultPackageQty AS MinCloseQty,
    p.SiteCode        AS SiteCode
FROM dbo.vFVN_PCTP_Part AS p;';

DECLARE @Ddl nvarchar(max);
IF OBJECT_ID(N'dbo.vFVN_PCTP_ItemCatalog', N'V') IS NULL
    SET @Ddl = N'CREATE VIEW dbo.vFVN_PCTP_ItemCatalog AS ' + @ViewSql;
ELSE
    SET @Ddl = N'ALTER VIEW dbo.vFVN_PCTP_ItemCatalog AS ' + @ViewSql;

EXEC(@Ddl);
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '151')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('151', N'Deploy IFS-backed PCTP item catalog compatibility view');
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '151';
GO
