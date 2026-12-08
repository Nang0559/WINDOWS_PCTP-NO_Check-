/*
 Migration 223: component PO line part name (Tên phụ tùng) falls back to the IFS part master.

 Why: the PO upload (Excel Template_DatHangLinhKien / Bravo) carries no part description, so MES.FVN_ComponentPurchaseOrderLine.PartDescription was
      stored empty and the "Chi tiết phụ tùng" grid (MES.vw_FVN_UiComponentPoLine) showed an empty "Tên phụ tùng" column. The same empty name reached
      the carton label (PartName) and the shortfall / receiving screens.
 Changes
   1. Back-fill: blank PartDescription of existing PO lines = IFS.FVN_InventoryPart.Description (same Site + PartNo, cut to 250 characters).
   2. MES.usp_FVN_ComponentPO_ImportV2 (211 body): the inserted PartDescription = the Excel value when given, otherwise the IFS part description.
      Patched from the stored definition and refused when the expected text is not found (nothing is changed then).
   3. MES.vw_FVN_UiComponentPoLine (220 body): PartDescription = the stored name, otherwise the IFS part description, so a part synced from IFS later
      still shows its name.
 SQL Server 2016 compatible. Apply after 222. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59870, 'Migration 223 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '222')
    THROW 59871, 'Migration 222 must be registered before 223.', 1;
IF OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentPurchaseOrderLine', N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2', N'P') IS NULL OR OBJECT_ID(N'MES.vw_FVN_UiComponentPoLine', N'V') IS NULL
    THROW 59872, 'IFS.FVN_InventoryPart, the PO line table, usp_FVN_ComponentPO_ImportV2 or vw_FVN_UiComponentPoLine is missing.', 1;
GO

/* 1. Back-fill existing lines. */
UPDATE l SET PartDescription = LEFT(p.Description, 250)
  FROM MES.FVN_ComponentPurchaseOrderLine l
  JOIN IFS.FVN_InventoryPart p ON p.SiteCode = l.SiteCode AND p.PartNo = l.PartNo
 WHERE NULLIF(LTRIM(RTRIM(l.PartDescription)), N'') IS NULL
   AND NULLIF(LTRIM(RTRIM(p.Description)), N'') IS NOT NULL;
GO

/* 2. Import: take the name from the IFS part master when the file has none. */
DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2'));
DECLARE @Old nvarchar(200) = N'@SiteCode, l.PartNo, l.PartDescription, l.OrderQty,';
DECLARE @New nvarchar(300) = N'@SiteCode, l.PartNo, COALESCE(NULLIF(LTRIM(RTRIM(l.PartDescription)), N''''), LEFT(p.Description, 250)), l.OrderQty,';
IF CHARINDEX(N'LEFT(p.Description, 250)', @Def) = 0
BEGIN
    IF CHARINDEX(@Old, @Def) = 0
        THROW 59873, 'Migration 223 refused: the expected INSERT text of usp_FVN_ComponentPO_ImportV2 was not found; patch the part description by hand.', 1;
    SET @Def = REPLACE(@Def, @Old, @New);
    SET @Def = N'ALTER ' + SUBSTRING(@Def, CHARINDEX(N'PROCEDURE', @Def), LEN(@Def));
    EXEC (@Def);
END;
GO

/* 3. Grid view: stored name, otherwise the IFS part description. */
EXEC(N'ALTER VIEW MES.vw_FVN_UiComponentPoLine
AS
SELECT l.PurchaseOrderId, l.SiteCode, l.[LineNo] AS [LineNo], l.PartNo,
       COALESCE(NULLIF(LTRIM(RTRIM(l.PartDescription)), N''''), p.Description) AS PartDescription,
       l.OrderQty, l.ReceivedQty,
       l.OrderQty - l.ReceivedQty - l.ShortClosedQty AS DiffQty, l.UnitCode, l.NeedByDate, l.ShortClosedQty
FROM MES.FVN_ComponentPurchaseOrderLine l
LEFT JOIN IFS.FVN_InventoryPart p ON p.SiteCode = l.SiteCode AND p.PartNo = l.PartNo;');
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '223')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('223', N'Component PO line part name falls back to the IFS part master (back-fill, import, grid view)');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '223';
GO
