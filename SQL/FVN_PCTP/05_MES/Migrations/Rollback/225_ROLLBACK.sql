/* Rollback 225: drop triggers, view, procedure and unregister. MaterialLotId values already written (and the column on
   FVN_PhieuTraHangCT) are kept: they are correct links. Drop the column manually only if you must. */
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59908, 'Rollback 225 may run only in FVN_PCTP.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_TraceToDelivery', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_TraceToDelivery;
IF OBJECT_ID(N'MES.vw_FVN_LotReplacementLink', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotReplacementLink;
GO
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'DROP TRIGGER dbo.' + QUOTENAME(name) + N';' + CHAR(10)
FROM sys.triggers WHERE name LIKE N'tr[_]FVN[_]%[_]ResolveMaterialLot' AND parent_class = 1;
EXEC(@sql);
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '225';
GO
