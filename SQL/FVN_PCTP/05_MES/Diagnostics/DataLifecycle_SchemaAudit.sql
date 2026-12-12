/*
 Data Lifecycle schema audit for FVN_PCTP.
 READ-ONLY DIAGNOSTIC. This is NOT a migration and does not change schema or data.
 Target: SQL Server 2016 compatibility level 130; uses no STRING_AGG or CREATE OR ALTER.
 Run in FVN_PCTP with an account able to read database catalog/partition metadata.
 Capture all result sets before designing partition/archive migrations.
*/
SET NOCOUNT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 63700, N'Data Lifecycle audit must run in FVN_PCTP.', 1;

-------------------------------------------------------------------------------
-- 0. Engine, edition, compatibility, recovery model and database files.
-------------------------------------------------------------------------------
SELECT
    DB_NAME() AS DatabaseName,
    CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')) AS ProductVersion,
    CONVERT(nvarchar(128), SERVERPROPERTY('ProductLevel')) AS ProductLevel,
    CONVERT(nvarchar(128), SERVERPROPERTY('Edition')) AS Edition,
    CONVERT(int, SERVERPROPERTY('EngineEdition')) AS EngineEdition,
    d.compatibility_level,
    d.recovery_model_desc,
    d.page_verify_option_desc,
    d.is_read_committed_snapshot_on,
    d.is_auto_create_stats_on,
    d.is_auto_update_stats_on,
    d.is_auto_update_stats_async_on
FROM sys.databases AS d
WHERE d.database_id = DB_ID();

SELECT
    df.file_id, df.name AS LogicalFileName, df.type_desc,
    fg.name AS FilegroupName, df.physical_name,
    CONVERT(decimal(19,2), df.size * 8.0 / 1024) AS SizeMB,
    CASE WHEN df.max_size = -1 THEN N'UNLIMITED'
         ELSE CONVERT(nvarchar(30), CONVERT(decimal(19,2), df.max_size * 8.0 / 1024)) END AS MaxSizeMB,
    df.growth, df.is_percent_growth
FROM sys.database_files AS df
LEFT JOIN sys.filegroups AS fg ON fg.data_space_id = df.data_space_id
ORDER BY df.type, df.file_id;

-------------------------------------------------------------------------------
-- 1. All user tables: approximate row count and allocated size.
-- Counts are catalog metadata, not COUNT(*) scans.
-------------------------------------------------------------------------------
;WITH P AS
(
    SELECT object_id,
           SUM(CASE WHEN index_id IN (0,1) THEN row_count ELSE CONVERT(bigint,0) END) AS RowCount,
           SUM(reserved_page_count) AS ReservedPages,
           SUM(used_page_count) AS UsedPages
    FROM sys.dm_db_partition_stats
    GROUP BY object_id
)
SELECT
    s.name AS SchemaName, t.name AS TableName,
    ISNULL(p.RowCount,0) AS ApproxRowCount,
    CONVERT(decimal(19,2), ISNULL(p.ReservedPages,0) * 8.0 / 1024) AS ReservedMB,
    CONVERT(decimal(19,2), ISNULL(p.UsedPages,0) * 8.0 / 1024) AS UsedMB,
    t.create_date, t.modify_date
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id=t.schema_id
LEFT JOIN P AS p ON p.object_id=t.object_id
WHERE t.is_ms_shipped=0
ORDER BY ISNULL(p.ReservedPages,0) DESC, s.name, t.name;

-------------------------------------------------------------------------------
-- 2. Candidate temporal columns. This does not assume which date is business
-- effective time; validate semantics and nullability before partitioning.
-------------------------------------------------------------------------------
SELECT
    s.name AS SchemaName, t.name AS TableName, c.column_id, c.name AS ColumnName,
    ty.name AS DataType, c.max_length, c.precision, c.scale,
    c.is_nullable, c.is_identity,
    dc.definition AS DefaultDefinition
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id=t.schema_id
JOIN sys.columns AS c ON c.object_id=t.object_id
JOIN sys.types AS ty ON ty.user_type_id=c.user_type_id
LEFT JOIN sys.default_constraints AS dc
  ON dc.parent_object_id=c.object_id AND dc.parent_column_id=c.column_id
WHERE t.is_ms_shipped=0
  AND ty.name IN (N'date',N'datetime',N'datetime2',N'smalldatetime',N'datetimeoffset')
ORDER BY s.name,t.name,c.column_id;

-------------------------------------------------------------------------------
-- 3. Foreign-key dependency map. Partition switching and archive deletion
-- must not be designed until every inbound/outbound dependency is understood.
-------------------------------------------------------------------------------
SELECT
    ps.name AS ParentSchema, pt.name AS ParentTable, fk.name AS ForeignKeyName,
    rs.name AS ReferencedSchema, rt.name AS ReferencedTable,
    fk.is_disabled, fk.is_not_trusted, fk.delete_referential_action_desc,
    STUFF((
        SELECT N', ' + QUOTENAME(pc.name) + N' -> ' + QUOTENAME(rc.name)
        FROM sys.foreign_key_columns fkc
        JOIN sys.columns pc ON pc.object_id=fkc.parent_object_id AND pc.column_id=fkc.parent_column_id
        JOIN sys.columns rc ON rc.object_id=fkc.referenced_object_id AND rc.column_id=fkc.referenced_column_id
        WHERE fkc.constraint_object_id=fk.object_id
        ORDER BY fkc.constraint_column_id
        FOR XML PATH(''), TYPE).value('.','nvarchar(max)'),1,2,N'') AS ColumnMapping
FROM sys.foreign_keys AS fk
JOIN sys.tables AS pt ON pt.object_id=fk.parent_object_id
JOIN sys.schemas AS ps ON ps.schema_id=pt.schema_id
JOIN sys.tables AS rt ON rt.object_id=fk.referenced_object_id
JOIN sys.schemas AS rs ON rs.schema_id=rt.schema_id
ORDER BY ps.name,pt.name,fk.name;

-------------------------------------------------------------------------------
-- 4. Index definitions and partition placement for every user table.
-- Key and INCLUDE columns are emitted separately; XML PATH is SQL 2016-safe.
-------------------------------------------------------------------------------
SELECT
    s.name AS SchemaName, t.name AS TableName, i.name AS IndexName,
    i.type_desc, i.is_primary_key, i.is_unique, i.is_disabled,
    ds.name AS DataSpaceName, ds.type_desc AS DataSpaceType,
    STUFF((
        SELECT N', ' + QUOTENAME(c.name) +
               CASE WHEN ic.is_descending_key=1 THEN N' DESC' ELSE N' ASC' END
        FROM sys.index_columns ic
        JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
        WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id
          AND ic.key_ordinal>0
        ORDER BY ic.key_ordinal
        FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS KeyColumns,
    STUFF((
        SELECT N', ' + QUOTENAME(c.name)
        FROM sys.index_columns ic
        JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
        WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id
          AND ic.is_included_column=1
        ORDER BY ic.index_column_id
        FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS IncludedColumns
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id=t.schema_id
JOIN sys.indexes AS i ON i.object_id=t.object_id
LEFT JOIN sys.data_spaces AS ds ON ds.data_space_id=i.data_space_id
WHERE t.is_ms_shipped=0 AND i.index_id>0
ORDER BY s.name,t.name,i.index_id;

-------------------------------------------------------------------------------
-- 5. Current partitioning state (including nonpartitioned tables).
-- The filegroup join handles ordinary filegroup-backed indexes as well as
-- partition-scheme-backed indexes.
-------------------------------------------------------------------------------
SELECT
    s.name AS SchemaName,t.name AS TableName,i.name AS IndexName,
    p.partition_number,p.rows,
    fg.name AS FilegroupName,
    pf.name AS PartitionFunctionName, pf.type_desc AS PartitionFunctionType,
    pf.boundary_value_on_right,
    ps.name AS PartitionSchemeName
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN sys.indexes i ON i.object_id=t.object_id AND i.index_id IN(0,1)
JOIN sys.partitions p ON p.object_id=i.object_id AND p.index_id=i.index_id
LEFT JOIN sys.destination_data_spaces dds
  ON dds.partition_scheme_id=i.data_space_id AND dds.destination_id=p.partition_number
LEFT JOIN sys.filegroups fg
  ON fg.data_space_id=CASE WHEN dds.data_space_id IS NULL THEN i.data_space_id ELSE dds.data_space_id END
LEFT JOIN sys.partition_schemes ps ON ps.data_space_id=i.data_space_id
LEFT JOIN sys.partition_functions pf ON pf.function_id=ps.function_id
WHERE t.is_ms_shipped=0
ORDER BY s.name,t.name,p.partition_number;

-------------------------------------------------------------------------------
-- 6. High-interest objects known from MES migrations. Presence and row count
-- only; the actual object inventory above remains authoritative.
-------------------------------------------------------------------------------
;WITH P AS
(
    SELECT object_id,
           SUM(CASE WHEN index_id IN(0,1) THEN row_count ELSE CONVERT(bigint,0) END) AS RowCount,
           SUM(reserved_page_count) AS ReservedPages
    FROM sys.dm_db_partition_stats GROUP BY object_id
),
Wanted AS
(
    SELECT N'MES' AS SchemaName,N'FVN_InventoryTransaction' AS TableName UNION ALL
    SELECT N'MES',N'FVN_InventoryBalance' UNION ALL
    SELECT N'MES',N'FVN_MaterialLot' UNION ALL
    SELECT N'MES',N'FVN_MaterialExecutionEvent' UNION ALL
    SELECT N'MES',N'FVN_FinishedLotGenealogy' UNION ALL
    SELECT N'MES',N'FVN_DeliverySession' UNION ALL
    SELECT N'MES',N'FVN_DeliverySessionLine' UNION ALL
    SELECT N'MES',N'FVN_DeliveryScan' UNION ALL
    SELECT N'MES',N'FVN_DeliveryAllocation' UNION ALL
    SELECT N'dbo',N'FVN_StockHistory' UNION ALL
    SELECT N'dbo',N'FVN_InspectionLog' UNION ALL
    SELECT N'dbo',N'FVN_DeliveryCommandLedger' UNION ALL
    SELECT N'dbo',N'FVN_DeliveryCommandQr' UNION ALL
    SELECT N'dbo',N'FVN_LUUPHIEUGIAOHANG' UNION ALL
    SELECT N'dbo',N'FVN_LUUDOCQRCODE' UNION ALL
    SELECT N'dbo',N'FVN_DocQrCode' UNION ALL
    SELECT N'dbo',N'FVN_DocQrCodeDb' UNION ALL
    SELECT N'MES',N'FVN_HandlingUnit' UNION ALL
    SELECT N'MES',N'FVN_HandlingUnitContent' UNION ALL
    SELECT N'MES',N'FVN_IfsSyncBatch' UNION ALL
    SELECT N'MES',N'FVN_IfsBomBucketStage'
)
SELECT w.SchemaName,w.TableName,
       CASE WHEN t.object_id IS NULL THEN N'MISSING' ELSE N'FOUND' END AS ObjectState,
       ISNULL(p.RowCount,0) AS ApproxRowCount,
       CONVERT(decimal(19,2),ISNULL(p.ReservedPages,0)*8.0/1024) AS ReservedMB
FROM Wanted w
LEFT JOIN sys.schemas s ON s.name=w.SchemaName
LEFT JOIN sys.tables t ON t.schema_id=s.schema_id AND t.name=w.TableName
LEFT JOIN P p ON p.object_id=t.object_id
ORDER BY w.SchemaName,w.TableName;

-------------------------------------------------------------------------------
-- 7. Migration ledger status. The deployment ledger name varies in early
-- MES generations; report both without changing either.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NOT NULL
    SELECT N'MES.FVN_SchemaMigration' AS LedgerName,MigrationVersion,MigrationName,AppliedAtUtc
    FROM MES.FVN_SchemaMigration
    ORDER BY TRY_CONVERT(int,MigrationVersion),MigrationVersion;
ELSE IF OBJECT_ID(N'MES.SchemaMigration',N'U') IS NOT NULL
    SELECT N'MES.SchemaMigration' AS LedgerName,MigrationVersion,MigrationName,AppliedAtUtc
    FROM MES.SchemaMigration
    ORDER BY TRY_CONVERT(int,MigrationVersion),MigrationVersion;
ELSE
    SELECT N'No recognized MES migration ledger found.' AS LedgerState;

-------------------------------------------------------------------------------
-- 8. Safety note: no row-level scans, DDL, DML, partition changes or cleanup
-- are performed by this script.
-------------------------------------------------------------------------------
SELECT N'READ_ONLY: no schema/data changes were made. Preserve all result sets for review.' AS AuditResult;
GO
