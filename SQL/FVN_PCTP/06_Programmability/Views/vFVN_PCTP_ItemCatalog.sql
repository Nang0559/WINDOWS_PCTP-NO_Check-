/*
dbo.vFVN_PCTP_ItemCatalog
Replaces legacy vB20Item / B20Item reads in PCTP.
Source: IFS part master via dbo.vFVN_PCTP_Part (migration 014).
SQL Server compatible: use separate dynamic CREATE VIEW / ALTER VIEW batch,
not CREATE OR ALTER VIEW.
Columns: Id, Code, Name, Model, UnitMeas, MinCloseQty, SiteCode.
*/
IF DB_NAME() <> N'FVN_PCTP'
    THROW 51401, N'Chỉ chạy trong database FVN_PCTP.', 1;
IF OBJECT_ID(N'dbo.vFVN_PCTP_Part', N'V') IS NULL
    THROW 51402, N'dbo.vFVN_PCTP_Part chưa tồn tại. Hãy chạy migration 014 trước.', 1;
IF OBJECT_ID(N'dbo.vFVN_PCTP_ItemCatalog') IS NOT NULL
   AND OBJECT_ID(N'dbo.vFVN_PCTP_ItemCatalog', N'V') IS NULL
    THROW 51403, N'dbo.vFVN_PCTP_ItemCatalog đã tồn tại nhưng không phải VIEW.', 1;
GO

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
