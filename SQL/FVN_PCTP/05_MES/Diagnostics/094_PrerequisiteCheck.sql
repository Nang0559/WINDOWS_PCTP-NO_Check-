/*
 094_PrerequisiteCheck.sql - READ ONLY. Run in FVN_PCTP before migrations 093/094 (or after they report missing prerequisites).
 Result 1: ordered migrations of the repo that are NOT recorded in MES.FVN_SchemaMigration (apply them in this order).
 Result 2: objects used by 093/094 and whether they exist.
 Result 3: migrations recorded in the database (for comparison).
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 51490, N'Run only in database FVN_PCTP.', 1;

DECLARE @expected TABLE (v varchar(10) PRIMARY KEY);
DECLARE @i int = 0;
WHILE @i <= 94
BEGIN
    -- the repo has no files for 040-044, 074 and 087; 045 exists but is an empty file
    IF @i NOT IN (40,41,42,43,44,74,87)
        INSERT @expected (v) VALUES (RIGHT('000' + CONVERT(varchar(3), @i), 3));
    SET @i += 1;
END;

SELECT e.v AS MissingMigration,
       CASE WHEN e.v = '045' THEN 'repo file is EMPTY (0 bytes): nothing to apply' ELSE 'apply in numeric order' END AS Note
FROM @expected AS e
WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration AS m WHERE m.MigrationVersion = e.v)
ORDER BY e.v;

SELECT o.ObjectName,
       CASE WHEN OBJECT_ID(o.ObjectName) IS NULL THEN 'MISSING' ELSE 'ok' END AS Status,
       o.CreatedBy
FROM (VALUES
    (N'dbo.FVN_PCTPSite',                  '014'), (N'dbo.FVN_STOCKTP',        '015'),
    (N'dbo.FVN_SlotLot',                   '015'), (N'dbo.FVN_Warehouse', '014'), (N'dbo.FVN_Rack', '014'), (N'dbo.FVN_Slot', '014'), (N'dbo.vFVN_STOCKTP',       '015'),
    (N'dbo.FVN_PartOperationalProfile',    '014'), (N'IFS.FVN_InventoryPart',  '012'),
    (N'MES.FVN_MaterialLot',               '002'), (N'MES.FVN_ProductionOrder','002/034'),
    (N'MES.FVN_InventoryBalance',          '002'), (N'MES.FVN_InventoryTransaction','002'),
    (N'MES.FVN_ProductionLot',             '034'), (N'dbo.vFVN_MES_ProductionReceiptWorklist','034'),
    (N'dbo.usp_FVN_PCTP_PostStockMovement','025'), (N'dbo.usp_FVN_Report_CurrentStock','093'),
    (N'dbo.vFVN_NhapTP',                   '094')
) AS o(ObjectName, CreatedBy)
ORDER BY CASE WHEN OBJECT_ID(o.ObjectName) IS NULL THEN 0 ELSE 1 END, o.ObjectName;

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration ORDER BY MigrationVersion;
