/* Rollback 223: restore the 220 view body and the 211 import INSERT text; unregister 223. The back-filled names are kept (harmless data). */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59874, 'Rollback 223 may run only in FVN_PCTP.', 1;
GO
EXEC(N'ALTER VIEW MES.vw_FVN_UiComponentPoLine
AS
SELECT l.PurchaseOrderId, l.SiteCode, l.[LineNo] AS [LineNo], l.PartNo, l.PartDescription, l.OrderQty, l.ReceivedQty,
       l.OrderQty - l.ReceivedQty - l.ShortClosedQty AS DiffQty, l.UnitCode, l.NeedByDate, l.ShortClosedQty
FROM MES.FVN_ComponentPurchaseOrderLine l;');
GO
DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2'));
DECLARE @New nvarchar(200) = N'@SiteCode, l.PartNo, l.PartDescription, l.OrderQty,';
DECLARE @Old nvarchar(300) = N'@SiteCode, l.PartNo, COALESCE(NULLIF(LTRIM(RTRIM(l.PartDescription)), N''''), LEFT(p.Description, 250)), l.OrderQty,';
IF CHARINDEX(@Old, @Def) > 0
BEGIN
    SET @Def = REPLACE(@Def, @Old, @New);
    SET @Def = N'ALTER ' + SUBSTRING(@Def, CHARINDEX(N'PROCEDURE', @Def), LEN(@Def));
    EXEC (@Def);
END;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '223';
GO
