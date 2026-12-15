/*
 Diagnostic (READ ONLY, changes nothing): evidence for "is the old (legacy) architecture still used or obsolete?".
 Run in FVN_PCTP (SQL Server 2016+, needs VIEW SERVER STATE for E3 usage counters; without it E3 still lists where each procedure exists).
 Not executed on SQL Server by the author.

   E1  Were 209 / 209A / 209B / 210 (legacy inventory retirement) applied on this database?
   E2  MES.usp_FVN_LegacyInventory_RetirementGate with @IgnoreData = 1: blockers G01 (dependent objects), G03 (foreign keys).
       (migration 210 refuses to run while this gate has a blocker). The migration ledger row alone is NOT the gate result.
   E3  The 12 legacy procedures the delivery / report code calls (see Diagnostics/211_PctpAppDependencyCheck.sql R1):
       in WHICH database on this instance each one exists, and how often it ran since the plan cache was last cleared
       (sys.dm_exec_procedure_stats: counters reset on service restart / plan eviction; "0 / NULL" is weak evidence of "unused",
       a high count is strong evidence of "in use").
   E4  Row counts of the legacy tables that live in FVN_PCTP (an empty table = nothing has written to it).
   E5  Objects that mention STOCKTP, split into "FVN_STOCKTP" (the real table name) and a bare "STOCKTP" (needs the old synonym).
 Reading the result:
   - A legacy procedure found only in another database (for example B7R2_FCC) with a recent LastExecLocal is LIVE legacy:
     the application still reaches it through the B7R2_FCCdb connection. Do not hide or delete the menu that calls it.
   - A procedure found nowhere, or whose Status in 211 is MISSING while the app is pointed at FVN_PCTP, is already broken, not "obsolete".
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59810, 'Run this diagnostic in FVN_PCTP only.', 1;

/* E1 */
SELECT v.Ver AS MigrationVersion,
       CASE WHEN m.MigrationVersion IS NULL THEN 'NOT APPLIED' ELSE 'APPLIED' END AS Status,
       m.AppliedAtUtc
FROM (VALUES (N'209'),(N'209A'),(N'209B'),(N'210')) v(Ver)
LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion = v.Ver
ORDER BY v.Ver;

/* E2 */
IF OBJECT_ID(N'MES.usp_FVN_LegacyInventory_RetirementGate', N'P') IS NULL
    SELECT N'RetirementGate procedure not found (migration 209 not applied or already removed).' AS GateNote;
ELSE
BEGIN
    DECLARE @Blockers int;
    EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers OUTPUT, @Quiet = 0, @IgnoreData = 1;
    SELECT @Blockers AS BlockerCount_IgnoreData;
END;

/* E3 */
CREATE TABLE #P (ProcName sysname NOT NULL PRIMARY KEY);
INSERT #P (ProcName) VALUES
 (N'Usp_Qrcode_LOAD_PHIEU_DOCQR2405'),(N'Usp_Qrcode_Take_Lot2405'),(N'Usp_Qrcode_Take_LotYMVN2405'),
 (N'Usp_Qrcode_Take_LotYMVN'),(N'Usp_Qrcode_gheplot'),(N'Usp_BarCodeView_ThongKe_Tmp5'),
 (N'Usp_BarCodeView_ThongKe_Tmp5_YMVN'),(N'Usp_BarCodeView_Ghep_YMVN'),(N'Usp_QrCode_GhepLotYM1'),
 (N'Usp_QrCode_GhepLotYM2'),(N'Usp_GhepLotPrintYM1'),(N'sp_GetCurrentStockStatus');
CREATE TABLE #R (DbName sysname NOT NULL, ProcName sysname NOT NULL, ObjectId int NOT NULL,
                 ExecCount bigint NULL, LastExecLocal datetime NULL);
DECLARE @db sysname, @sql nvarchar(max);
DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE state_desc = N'ONLINE' AND database_id > 4 AND HAS_DBACCESS(name) = 1;
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'INSERT #R (DbName, ProcName, ObjectId) SELECT @d, p.ProcName, o.object_id FROM #P p JOIN '
             + QUOTENAME(@db) + N'.sys.objects o ON o.name = p.ProcName AND o.type = ''P'';';
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@d sysname', @d = @db;
    END TRY
    BEGIN CATCH
        SELECT @db AS SkippedDatabase, ERROR_MESSAGE() AS Reason;
    END CATCH;
    FETCH NEXT FROM dbs INTO @db;
END;
CLOSE dbs; DEALLOCATE dbs;

BEGIN TRY
    UPDATE r SET ExecCount = s.execution_count, LastExecLocal = s.last_execution_time
    FROM #R r
    JOIN sys.dm_exec_procedure_stats s ON s.database_id = DB_ID(r.DbName) AND s.object_id = r.ObjectId;
END TRY
BEGIN CATCH
    SELECT N'No permission for sys.dm_exec_procedure_stats (VIEW SERVER STATE): usage counters unavailable.' AS UsageNote;
END CATCH;

SELECT p.ProcName,
       ISNULL(r.DbName, N'(not found in any database on this instance)') AS FoundIn,
       r.ExecCount AS ExecCountSincePlanCacheReset,
       r.LastExecLocal
FROM #P p
LEFT JOIN #R r ON r.ProcName = p.ProcName
ORDER BY p.ProcName, r.DbName;

/* E4 */
SELECT t.name AS TableName, SUM(CASE WHEN p.index_id IN (0, 1) THEN p.rows ELSE 0 END) AS TotalRows
FROM sys.tables t
JOIN sys.partitions p ON p.object_id = t.object_id
WHERE t.name IN (N'FVN_STOCKTP', N'FVN_StockHistory', N'FVN_LUUPHIEUGIAOHANG', N'FVN_IFSPHIEUGIAOHANG',
                 N'FVN_DocQrCode', N'FVN_SlotLot')
GROUP BY t.name
ORDER BY t.name;

/* E5 */
SELECT SCHEMA_NAME(o.schema_id) + N'.' + o.name AS ObjectName, o.type_desc,
       CASE WHEN m.definition LIKE N'%FVN[_]STOCKTP%' THEN 1 ELSE 0 END AS RefsFvnStockTp,
       CASE WHEN REPLACE(m.definition, N'FVN_STOCKTP', N'') LIKE N'%STOCKTP%' THEN 1 ELSE 0 END AS RefsBareStockTp
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id = m.object_id
WHERE m.definition LIKE N'%STOCKTP%'
  AND o.name NOT LIKE N'%LegacyRetire%'
  AND o.name NOT IN (N'vFVN_STOCKTP', N'TR_FVN_STOCKTP_NoQuantityWrite', N'usp_FVN_MaterialLotId_Backfill',
                     N'usp_FVN_LegacyInventory_RetirementGate')
ORDER BY o.type_desc, ObjectName;

DROP TABLE #R; DROP TABLE #P;
