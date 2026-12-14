/*
 Post-check for migration 306a (and the precondition for 307). READ-ONLY. SQL Server 2016.
 1. The six restored columns exist in MES.vw_FVN_HandlingUnitWipBalance.
 2. Every object that references the view only references columns that exist (via sys.dm_sql_referenced_entities).
 3. Ledger rows for 300 / 306a / 307.
 Expected: section 1 all PRESENT; section 2 returns no rows.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60695,N'Chạy trong FVN_PCTP.',1;

SELECT x.ColumnName,
       CASE WHEN COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance', x.ColumnName) IS NULL THEN 'MISSING' ELSE 'PRESENT' END AS Result
FROM (VALUES(N'EffectivePackedQty'),(N'DirectReturnedQty'),(N'SplitOutQty'),(N'SplitInQty'),(N'MergeOutQty'),(N'MergeInQty')) x(ColumnName)
ORDER BY x.ColumnName;

IF OBJECT_ID(N'tempdb..#Bad',N'U') IS NOT NULL DROP TABLE #Bad;
CREATE TABLE #Bad(ReferencingObject nvarchar(300), ReferencedColumn sysname NULL, Problem nvarchar(400));

DECLARE @Obj nvarchar(300);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT QUOTENAME(SCHEMA_NAME(o.schema_id)) + N'.' + QUOTENAME(o.name)
    FROM sys.sql_expression_dependencies d
    INNER JOIN sys.objects o ON o.object_id = d.referencing_id
    WHERE d.referenced_id = OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance')
      AND o.type IN ('P','V','TR','FN','IF','TF');
OPEN c; FETCH NEXT FROM c INTO @Obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        INSERT #Bad(ReferencingObject, ReferencedColumn, Problem)
        SELECT @Obj, r.referenced_minor_name, N'Column not found in the view'
        FROM sys.dm_sql_referenced_entities(@Obj, N'OBJECT') r
        WHERE r.referenced_entity_name = N'vw_FVN_HandlingUnitWipBalance'
          AND r.referenced_minor_name IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM sys.columns k
                          WHERE k.object_id = OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance') AND k.name = r.referenced_minor_name);
    END TRY
    BEGIN CATCH
        INSERT #Bad(ReferencingObject, ReferencedColumn, Problem) VALUES(@Obj, NULL, LEFT(ERROR_MESSAGE(),400));
    END CATCH;
    FETCH NEXT FROM c INTO @Obj;
END;
CLOSE c; DEALLOCATE c;

SELECT ReferencingObject, ReferencedColumn, Problem FROM #Bad ORDER BY ReferencingObject, ReferencedColumn;

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN ('300','306','306a','307','308') ORDER BY MigrationVersion;
