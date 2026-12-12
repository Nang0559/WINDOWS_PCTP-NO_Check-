/*
 DataLifecycle_GateA_Checks.sql  (READ-ONLY diagnostic, SQL Server 2016 compatible)
 Run in FVN_PCTP and keep EVERY result set. It does not create objects, change data, validate constraints or run DBCC CHECKDB.
 Closes the open Gate A items of MES_DATA_LIFECYCLE_SCHEMA_AUDIT_20261212.md and adds the operational baseline that a 20-year plan needs:
   1  Server / engine banner
   2  Untrusted foreign keys: orphan row count per constraint (decides whether WITH CHECK CHECK CONSTRAINT is safe later)
   3  Migration ledger: numeric gaps, and postconditions for 071, 072, 169, 246 (+ informational 130, 131)
   4  Database options that matter for concurrency and recoverability
   5  Data / log files and autogrowth
   6  Backup history (FULL / DIFF / LOG) and the age of the last backup of each type
   7  Last known good CHECKDB (needs sysadmin; reported as NOT_AVAILABLE otherwise)
   8  SQL Agent jobs that look like backup / integrity / index maintenance
 Needs VIEW SERVER STATE and read access to msdb for sections 6-8; each section degrades to a message when permission is missing.
*/
SET NOCOUNT ON;
SET LOCK_TIMEOUT 5000;
SET DEADLOCK_PRIORITY LOW;

/* 1 */
SELECT DB_NAME() AS DatabaseName, SYSUTCDATETIME() AS CheckedAtUtc,
       CONVERT(nvarchar(50),SERVERPROPERTY('ProductVersion')) AS ProductVersion,
       CONVERT(nvarchar(50),SERVERPROPERTY('ProductLevel')) AS ProductLevel,
       CONVERT(nvarchar(50),SERVERPROPERTY('ProductUpdateLevel')) AS ProductUpdateLevel,
       CONVERT(nvarchar(100),SERVERPROPERTY('Edition')) AS Edition,
       N'READ_ONLY: no schema/data changes are made by this script.' AS ExecutionMode;

/* 2. Untrusted foreign keys -> orphan counts. MATCH SIMPLE: a row violates only when every FK column is NOT NULL and no parent row matches. */
DECLARE @fk TABLE(ConstraintName sysname, ChildTable nvarchar(300), ParentTable nvarchar(300), FkColumns nvarchar(1000),
                  OrphanRows bigint NULL, ErrorText nvarchar(400) NULL, NextStep nvarchar(600) NULL);
DECLARE @id int,@name sysname,@child nvarchar(300),@parent nvarchar(300),@cols nvarchar(1000),@notnull nvarchar(max),@match nvarchar(max),
        @sql nvarchar(max),@n bigint;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
 SELECT fk.object_id,fk.name,
        QUOTENAME(OBJECT_SCHEMA_NAME(fk.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(fk.parent_object_id)),
        QUOTENAME(OBJECT_SCHEMA_NAME(fk.referenced_object_id))+N'.'+QUOTENAME(OBJECT_NAME(fk.referenced_object_id))
 FROM sys.foreign_keys fk WHERE fk.is_not_trusted=1 AND fk.is_disabled=0
 ORDER BY fk.name;
OPEN c;
FETCH NEXT FROM c INTO @id,@name,@child,@parent;
WHILE @@FETCH_STATUS=0
BEGIN
    SELECT @cols=STUFF((SELECT N', '+pc.name FROM sys.foreign_key_columns k
                         JOIN sys.columns pc ON pc.object_id=k.parent_object_id AND pc.column_id=k.parent_column_id
                         WHERE k.constraint_object_id=@id ORDER BY k.constraint_column_id FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N''),
           @notnull=STUFF((SELECT N' AND c.'+QUOTENAME(pc.name)+N' IS NOT NULL' FROM sys.foreign_key_columns k
                         JOIN sys.columns pc ON pc.object_id=k.parent_object_id AND pc.column_id=k.parent_column_id
                         WHERE k.constraint_object_id=@id ORDER BY k.constraint_column_id FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,5,N''),
           @match=STUFF((SELECT N' AND p.'+QUOTENAME(rc.name)+N'=c.'+QUOTENAME(pc.name) FROM sys.foreign_key_columns k
                         JOIN sys.columns pc ON pc.object_id=k.parent_object_id AND pc.column_id=k.parent_column_id
                         JOIN sys.columns rc ON rc.object_id=k.referenced_object_id AND rc.column_id=k.referenced_column_id
                         WHERE k.constraint_object_id=@id ORDER BY k.constraint_column_id FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,5,N'');
    SET @sql=N'SELECT @n=COUNT_BIG(*) FROM '+@child+N' c WHERE '+@notnull+N' AND NOT EXISTS(SELECT 1 FROM '+@parent+N' p WHERE '+@match+N');';
    SET @n=NULL;
    BEGIN TRY
        EXEC sys.sp_executesql @sql,N'@n bigint OUTPUT',@n=@n OUTPUT;
        INSERT @fk VALUES(@name,@child,@parent,@cols,@n,NULL,
            CASE WHEN @n=0 THEN N'No orphan rows. A separate reviewed change may run: ALTER TABLE '+@child+N' WITH CHECK CHECK CONSTRAINT '+QUOTENAME(@name)+N';'
                 ELSE N'Orphan rows exist: list and fix them first; do NOT validate or drop the constraint.' END);
    END TRY
    BEGIN CATCH
        INSERT @fk VALUES(@name,@child,@parent,@cols,NULL,LEFT(ERROR_MESSAGE(),400),N'Check failed (lock timeout or permission); rerun in a quiet window.');
    END CATCH;
    FETCH NEXT FROM c INTO @id,@name,@child,@parent;
END;
CLOSE c; DEALLOCATE c;
SELECT * FROM @fk ORDER BY ChildTable,ConstraintName;

/* 3. Migration ledger */
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    SELECT N'MES.FVN_SchemaMigration is missing' AS LedgerProblem;
ELSE
BEGIN
    SELECT COUNT(*) AS LedgerRows,
           MAX(TRY_CONVERT(int,MigrationVersion)) AS MaxNumericVersion
    FROM MES.FVN_SchemaMigration;

    ;WITH n AS (SELECT TOP (1000) ROW_NUMBER() OVER(ORDER BY (SELECT NULL)) AS v FROM sys.all_objects a CROSS JOIN sys.all_objects b),
          mx AS (SELECT MAX(TRY_CONVERT(int,MigrationVersion)) AS m FROM MES.FVN_SchemaMigration)
    SELECT n.v AS NumericVersionNotInLedger
    FROM n CROSS JOIN mx
    WHERE n.v<=mx.m
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration l WHERE TRY_CONVERT(int,l.MigrationVersion)=n.v)
    ORDER BY n.v;

    DECLARE @chk TABLE(MigrationVersion varchar(10), LedgerHasVersion bit, Result varchar(24), Detail nvarchar(600));
    DECLARE @applyDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'IFS.usp_ApplySyncBatch',N'P'));
    INSERT @chk
    SELECT '071',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='071') THEN 1 ELSE 0 END,
           CASE WHEN @applyDef IS NOT NULL AND CHARINDEX(N'THROW 51202',@applyDef)=0 AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='073')
                THEN 'SUPERSEDED_BY_073' ELSE 'NEEDS_REVIEW' END,
           N'071 and 072 patched the apply guard; 073 removes it with the exact terminator. Superseded when 073 is recorded and IFS.usp_ApplySyncBatch no longer contains THROW 51202.'
    UNION ALL
    SELECT '072',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='072') THEN 1 ELSE 0 END,
           CASE WHEN @applyDef IS NOT NULL AND CHARINDEX(N'THROW 51202',@applyDef)=0 AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='073')
                THEN 'SUPERSEDED_BY_073' ELSE 'NEEDS_REVIEW' END,
           N'See 071.'
    UNION ALL
    SELECT '169',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='169') THEN 1 ELSE 0 END,
           CASE WHEN OBJECT_ID(N'MES.FVN_LotLayoutSiteReadiness',N'U') IS NOT NULL
                 AND OBJECT_ID(N'MES.usp_FVN_LotLayoutReadiness_Set',N'P') IS NOT NULL
                 AND OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SeedSiteV1',N'P') IS NOT NULL
                 AND OBJECT_ID(N'MES.ufn_FVN_LotNo_IsWellFormed') IS NOT NULL
                 AND OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Checksum') IS NOT NULL
                 AND OBJECT_ID(N'MES.usp_FVN_LotNoLayout_ExportForDb57',N'P') IS NOT NULL
                 AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Retire',N'P')),N'') LIKE N'%55760%'
                THEN 'POSTCONDITIONS_PRESENT' ELSE 'MISSING_OBJECTS' END,
           N'169 = LOT layout hardening (THROW 55760-55762, readiness table, SeedSiteV1, IsWellFormed). MISSING_OBJECTS means the hardening is really not applied: do not assume it from the ledger.'
    UNION ALL
    SELECT '246',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='246') THEN 1 ELSE 0 END,
           CASE WHEN OBJECT_ID(N'MES.vw_FVN_PartDefaultLocationMapHub',N'V') IS NOT NULL THEN 'POSTCONDITIONS_PRESENT' ELSE 'MISSING_OBJECTS' END,
           N'246 = MES.vw_FVN_PartDefaultLocationMapHub.'
    UNION ALL
    SELECT v.MigrationVersion,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion=v.MigrationVersion) THEN 1 ELSE 0 END,
           'NO_SCRIPT_IN_REPO',N'No migration file with this number exists on the reviewed branch; informational.'
    FROM (VALUES('130'),('131')) v(MigrationVersion);
    SELECT * FROM @chk ORDER BY MigrationVersion;
END;

/* 4. Database options */
SELECT d.name,d.recovery_model_desc,d.compatibility_level,d.page_verify_option_desc,
       d.is_read_committed_snapshot_on,d.snapshot_isolation_state_desc,
       d.is_auto_close_on,d.is_auto_shrink_on,d.is_auto_create_stats_on,d.is_auto_update_stats_on,d.is_auto_update_stats_async_on,
       d.is_query_store_on,d.log_reuse_wait_desc,
       CASE WHEN d.is_read_committed_snapshot_on=0 THEN N'READ_COMMITTED_SNAPSHOT is OFF: readers block on writers. Test RCSI on a restored copy before enabling.' ELSE N'' END AS Note1,
       CASE WHEN d.is_auto_shrink_on=1 OR d.is_auto_close_on=1 THEN N'AUTO_SHRINK / AUTO_CLOSE should be OFF.' ELSE N'' END AS Note2
FROM sys.databases d WHERE d.name=DB_NAME();

/* 5. Files */
SELECT f.name,f.type_desc,CONVERT(decimal(19,1),f.size*8/1024.0) AS SizeMB,
       CASE WHEN f.is_percent_growth=1 THEN CONVERT(varchar(20),f.growth)+'%' ELSE CONVERT(varchar(20),f.growth*8/1024)+' MB' END AS Growth,
       f.max_size,f.physical_name
FROM sys.database_files f ORDER BY f.type,f.file_id;

/* 6. Backups */
BEGIN TRY
    ;WITH b AS (
        SELECT s.type,s.backup_finish_date,s.backup_size,s.compressed_backup_size,s.is_copy_only,
               ROW_NUMBER() OVER(PARTITION BY s.type ORDER BY s.backup_finish_date DESC) AS rn
        FROM msdb.dbo.backupset s WHERE s.database_name=DB_NAME() AND s.type IN('D','I','L'))
    SELECT CASE b.type WHEN 'D' THEN 'FULL' WHEN 'I' THEN 'DIFF' WHEN 'L' THEN 'LOG' END AS BackupType,
           b.backup_finish_date AS LastFinishedLocal,DATEDIFF(HOUR,b.backup_finish_date,GETDATE()) AS AgeHours,
           CONVERT(decimal(19,1),b.backup_size/1048576.0) AS SizeMB,b.is_copy_only
    FROM b WHERE b.rn=1;
    IF NOT EXISTS(SELECT 1 FROM msdb.dbo.backupset WHERE database_name=DB_NAME() AND type='L')
       AND EXISTS(SELECT 1 FROM sys.databases WHERE name=DB_NAME() AND recovery_model_desc='FULL')
        SELECT N'WARNING: FULL recovery model but no LOG backup recorded. The log grows until it fills the disk and point-in-time recovery is impossible.' AS BackupWarning;
    SELECT TOP (10) s.backup_finish_date,CASE s.type WHEN 'D' THEN 'FULL' WHEN 'I' THEN 'DIFF' WHEN 'L' THEN 'LOG' END AS BackupType,
           m.physical_device_name
    FROM msdb.dbo.backupset s JOIN msdb.dbo.backupmediafamily m ON m.media_set_id=s.media_set_id
    WHERE s.database_name=DB_NAME() ORDER BY s.backup_finish_date DESC;
END TRY
BEGIN CATCH
    SELECT N'Backup history not readable: '+ERROR_MESSAGE() AS BackupHistoryError;
END CATCH;

/* 7. Last known good CHECKDB */
BEGIN TRY
    CREATE TABLE #dbinfo(ParentObject nvarchar(255),Object nvarchar(255),Field nvarchar(255),Value nvarchar(255));
    DECLARE @dbcc nvarchar(400)=N'DBCC DBINFO('+QUOTENAME(DB_NAME(),'''')+N') WITH TABLERESULTS, NO_INFOMSGS';
    INSERT #dbinfo EXEC(@dbcc);
    SELECT TOP (1) Value AS LastKnownGoodCheckDb,
           CASE WHEN TRY_CONVERT(datetime,Value)<DATEADD(DAY,-35,GETDATE()) OR TRY_CONVERT(datetime,Value)<'19000102'
                THEN N'WARNING: no successful CHECKDB in the last 35 days (or never).' ELSE N'OK' END AS Verdict
    FROM #dbinfo WHERE Field=N'dbi_dbccLastKnownGood';
    DROP TABLE #dbinfo;
END TRY
BEGIN CATCH
    SELECT N'NOT_AVAILABLE (needs sysadmin): '+ERROR_MESSAGE() AS LastKnownGoodCheckDb;
END CATCH;

/* 8. SQL Agent maintenance jobs */
BEGIN TRY
    SELECT j.name AS JobName,j.enabled,
           MAX(CASE WHEN st.command LIKE N'%BACKUP DATABASE%' OR st.command LIKE N'%DatabaseBackup%' THEN 1 ELSE 0 END) AS LooksLikeBackup,
           MAX(CASE WHEN st.command LIKE N'%CHECKDB%' OR st.command LIKE N'%DatabaseIntegrityCheck%' THEN 1 ELSE 0 END) AS LooksLikeIntegrityCheck,
           MAX(CASE WHEN st.command LIKE N'%REBUILD%' OR st.command LIKE N'%REORGANIZE%' OR st.command LIKE N'%IndexOptimize%' OR st.command LIKE N'%UPDATE STATISTICS%' THEN 1 ELSE 0 END) AS LooksLikeIndexOrStats
    FROM msdb.dbo.sysjobs j JOIN msdb.dbo.sysjobsteps st ON st.job_id=j.job_id
    GROUP BY j.name,j.enabled ORDER BY j.name;
END TRY
BEGIN CATCH
    SELECT N'SQL Agent job list not readable: '+ERROR_MESSAGE() AS AgentJobError;
END CATCH;
