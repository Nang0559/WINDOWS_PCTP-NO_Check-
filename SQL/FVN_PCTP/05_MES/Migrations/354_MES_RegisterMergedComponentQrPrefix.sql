/* 354 - Register legacy merged-component QR FVNG|<id> in the shared QR registry.
   Additive only: no QR payloads, stock, HU, counters, or emission switches are changed.
   Run after 348. SQL Server 2016+. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65450, N'Migration 354 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'dbo.FVN_QrPrefix', N'U') IS NULL
   OR OBJECT_ID(N'dbo.ufn_FVN_QrKind', N'FN') IS NULL
    THROW 65451, N'Cần migration 348 trước 354.', 1;
GO
IF NOT EXISTS (SELECT 1 FROM dbo.FVN_QrPrefix WHERE Prefix=N'FVNG|')
    INSERT dbo.FVN_QrPrefix(Prefix, Kind, IsLegacy, IsEmitted)
    VALUES(N'FVNG|', 'COMPONENT_MERGED', 1, 0);
ELSE IF EXISTS
(
    SELECT 1 FROM dbo.FVN_QrPrefix
    WHERE Prefix=N'FVNG|' AND (Kind<>'COMPONENT_MERGED' OR IsLegacy<>1 OR IsEmitted<>0)
)
    THROW 65452, N'FVNG| đã tồn tại nhưng metadata không đúng; cần kiểm tra thủ công, migration không tự ghi đè.', 1;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354')
    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES('354', N'Register legacy FVNG merged-component QR');
GO
SELECT Prefix, Kind, IsLegacy, IsEmitted
FROM dbo.FVN_QrPrefix
WHERE Prefix=N'FVNG|';
GO
