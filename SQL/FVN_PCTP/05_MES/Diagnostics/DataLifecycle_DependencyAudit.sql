/*
 DataLifecycle_DependencyAudit.sql  (READ-ONLY diagnostic, SQL Server 2016 compatible)
 Closes Gate A items 3-5 of MES_DATA_LIFECYCLE_SCHEMA_AUDIT_20261212.md that the table-level FK audit cannot answer:
   who else touches the lifecycle candidate tables (views, procedures, functions, triggers, synonyms, cross-database names, dynamic SQL),
   what a future archive move would fire or break (triggers, cascades, unindexed FKs, schema-bound / indexed views, CDC / temporal / replication),
   and which numeric keys or LOB columns will matter over 20 years.
 Run in FVN_PCTP and keep EVERY result set. Creates no objects, writes no data (table variables and catalog reads only), runs no DBCC,
 and reads no business rows. Needs VIEW DEFINITION; sections degrade to empty when a catalog is not readable.
 Section 3b searches module text for schema-qualified table names (brackets ignored): it finds dynamic SQL that sys.sql_expression_dependencies cannot see,
 but also false positives (comments, similar names). Treat it as a review list, not as proof.
*/
SET NOCOUNT ON;
SET LOCK_TIMEOUT 5000;
SET DEADLOCK_PRIORITY LOW;

DECLARE @Cand TABLE(SchemaName sysname NOT NULL, TableName sysname NOT NULL, ObjectId int NULL, Role varchar(30) NOT NULL, PRIMARY KEY(SchemaName,TableName));
INSERT @Cand(SchemaName,TableName,Role) VALUES
 ('MES','FVN_InventoryBalance','CURRENT_QTY'),('MES','FVN_InventoryTransaction','LEDGER'),('MES','FVN_MaterialLot','LOT_IDENTITY'),
 ('MES','FVN_MaterialReservation','RESERVATION'),
 ('MES','FVN_DeliverySession','DELIVERY_AGG'),('MES','FVN_DeliverySessionLine','DELIVERY_AGG'),('MES','FVN_DeliveryScan','DELIVERY_AGG'),
 ('MES','FVN_DeliveryAllocation','DELIVERY_AGG'),
 ('MES','FVN_HandlingUnit','HU'),('MES','FVN_HandlingUnitContent','HU'),('MES','FVN_HandlingUnitMaterialEvent','HU'),
 ('MES','FVN_FgLotCombine','FG_COMBINE'),('MES','FVN_FgLotCombineLine','FG_COMBINE'),
 ('MES','FVN_ProductionLot','PRODUCTION'),('MES','FVN_ProductionOrder','PRODUCTION'),
 ('dbo','FVN_SlotLot','LEGACY_STOCK'),('dbo','FVN_STOCKTP','LEGACY_STOCK'),('dbo','FVN_LUUPHIEUGIAOHANG','LEGACY_DELIVERY'),
 ('dbo','FVN_DeliveryCommandLedger','LEGACY_DELIVERY'),('dbo','FVN_DeliveryQrArchive','LEGACY_DELIVERY'),
 ('IFS','FVN_SyncBatch','IFS_STAGING'),('IFS','FVN_SyncStageRow','IFS_STAGING'),('IFS','FVN_SyncError','IFS_STAGING');
UPDATE c SET ObjectId=t.object_id
FROM @Cand c JOIN sys.tables t ON t.name=c.TableName AND SCHEMA_NAME(t.schema_id)=c.SchemaName;

/* 0. Which candidate tables exist on this database (a missing row = migration not applied here, not "no dependencies"). */
SELECT DB_NAME() AS DatabaseName,SYSUTCDATETIME() AS CheckedAtUtc,N'READ_ONLY: no schema/data changes are made by this script.' AS ExecutionMode;
SELECT c.SchemaName,c.TableName,c.Role,CASE WHEN c.ObjectId IS NULL THEN 'MISSING' ELSE 'PRESENT' END AS ExistsOnDatabase,
       ISNULL((SELECT SUM(p.row_count) FROM sys.dm_db_partition_stats p WHERE p.object_id=c.ObjectId AND p.index_id IN(0,1)),0) AS ApproxRows
FROM @Cand c ORDER BY c.Role,c.SchemaName,c.TableName;

/* 1. Summary per candidate: inbound / outbound FK, DML triggers, referencing modules. */
SELECT c.SchemaName,c.TableName,c.Role,
       (SELECT COUNT(*) FROM sys.foreign_keys f WHERE f.referenced_object_id=c.ObjectId AND f.parent_object_id<>c.ObjectId) AS InboundFk,
       (SELECT COUNT(*) FROM sys.foreign_keys f WHERE f.parent_object_id=c.ObjectId) AS OutboundFk,
       (SELECT COUNT(*) FROM sys.foreign_keys f WHERE f.referenced_object_id=c.ObjectId AND f.delete_referential_action<>0) AS InboundFkWithDeleteAction,
       (SELECT COUNT(*) FROM sys.triggers tr WHERE tr.parent_id=c.ObjectId) AS DmlTriggers,
       (SELECT COUNT(DISTINCT d.referencing_id) FROM sys.sql_expression_dependencies d WHERE d.referenced_id=c.ObjectId AND d.referencing_class=1) AS ReferencingModules
FROM @Cand c WHERE c.ObjectId IS NOT NULL ORDER BY c.Role,c.SchemaName,c.TableName;

/* 2. Inbound foreign keys of the candidates = the children an archive aggregate must carry. Cascade actions and trust matter for deletes. */
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName) AS ParentTable,
       QUOTENAME(OBJECT_SCHEMA_NAME(f.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(f.parent_object_id)) AS ChildTable,f.name AS ConstraintName,
       STUFF((SELECT N', '+pc.name FROM sys.foreign_key_columns k JOIN sys.columns pc ON pc.object_id=k.parent_object_id AND pc.column_id=k.parent_column_id
              WHERE k.constraint_object_id=f.object_id ORDER BY k.constraint_column_id FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS ChildColumns,
       f.delete_referential_action_desc AS OnDelete,f.update_referential_action_desc AS OnUpdate,f.is_disabled AS IsDisabled,f.is_not_trusted AS IsNotTrusted,
       ISNULL((SELECT SUM(p.row_count) FROM sys.dm_db_partition_stats p WHERE p.object_id=f.parent_object_id AND p.index_id IN(0,1)),0) AS ChildApproxRows
FROM @Cand c JOIN sys.foreign_keys f ON f.referenced_object_id=c.ObjectId AND f.parent_object_id<>c.ObjectId
WHERE c.ObjectId IS NOT NULL
ORDER BY c.Role,c.SchemaName,c.TableName,ChildTable,f.name;

/* 3a. Modules that depend on a candidate (catalog dependencies). Anything listed here must be reviewed before the table is moved, split or renamed. */
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName) AS Candidate,
       QUOTENAME(OBJECT_SCHEMA_NAME(d.referencing_id))+N'.'+QUOTENAME(OBJECT_NAME(d.referencing_id)) AS ReferencingObject,
       ro.type_desc AS ReferencingType,d.is_schema_bound_reference AS IsSchemaBound,d.is_caller_dependent AS IsCallerDependent,d.is_ambiguous AS IsAmbiguous
FROM @Cand c
JOIN sys.sql_expression_dependencies d ON d.referenced_id=c.ObjectId AND d.referencing_class=1
JOIN sys.objects ro ON ro.object_id=d.referencing_id
WHERE c.ObjectId IS NOT NULL
GROUP BY c.SchemaName,c.TableName,d.referencing_id,ro.type_desc,d.is_schema_bound_reference,d.is_caller_dependent,d.is_ambiguous
ORDER BY Candidate,ReferencingType,ReferencingObject;

/* 3b. Modules whose TEXT mentions a candidate but that have no catalog dependency row: dynamic SQL or stale metadata. Review list only. */
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName) AS Candidate,
       QUOTENAME(OBJECT_SCHEMA_NAME(m.object_id))+N'.'+QUOTENAME(OBJECT_NAME(m.object_id)) AS MentioningObject,
       o.type_desc AS ObjectType,N'NAME_MENTION_WITHOUT_DEPENDENCY_ROW' AS Finding
FROM @Cand c
JOIN sys.sql_modules m ON PATINDEX(N'%'+c.SchemaName+N'.'+c.TableName+N'[^A-Za-z0-9_$#@]%',REPLACE(REPLACE(m.definition,N'[',N''),N']',N'')+N' ')>0
JOIN sys.objects o ON o.object_id=m.object_id
WHERE c.ObjectId IS NOT NULL AND o.is_ms_shipped=0
  AND NOT EXISTS(SELECT 1 FROM sys.sql_expression_dependencies d WHERE d.referencing_id=m.object_id AND d.referenced_id=c.ObjectId)
ORDER BY Candidate,ObjectType,MentioningObject;

/* 4. Cross-database / linked-server names, synonyms and linked servers. An archive that renames or moves a table can break these silently. */
SELECT N'EXPRESSION_DEPENDENCY' AS Kind,QUOTENAME(OBJECT_SCHEMA_NAME(d.referencing_id))+N'.'+QUOTENAME(OBJECT_NAME(d.referencing_id)) AS ReferencingObject,
       d.referenced_server_name AS ReferencedServer,d.referenced_database_name AS ReferencedDatabase,d.referenced_schema_name AS ReferencedSchema,d.referenced_entity_name AS ReferencedEntity
FROM sys.sql_expression_dependencies d
WHERE (d.referenced_database_name IS NOT NULL AND d.referenced_database_name<>DB_NAME()) OR d.referenced_server_name IS NOT NULL
UNION ALL
SELECT N'SYNONYM',QUOTENAME(SCHEMA_NAME(s.schema_id))+N'.'+QUOTENAME(s.name),PARSENAME(s.base_object_name,4),PARSENAME(s.base_object_name,3),PARSENAME(s.base_object_name,2),PARSENAME(s.base_object_name,1)
FROM sys.synonyms s
UNION ALL
SELECT N'LINKED_SERVER',srv.name,srv.data_source,NULL,NULL,srv.product FROM sys.servers srv WHERE srv.is_linked=1
ORDER BY Kind,ReferencingObject;

/* 5. DML triggers on candidates. An archive INSERT / DELETE fires these; INSTEAD OF triggers change what the statement does. */
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName) AS Candidate,tr.name AS TriggerName,tr.is_instead_of_trigger AS IsInsteadOf,tr.is_disabled AS IsDisabled,
       STUFF((SELECT N', '+te.type_desc FROM sys.trigger_events te WHERE te.object_id=tr.object_id ORDER BY te.type_desc FOR XML PATH(N''),TYPE).value('.','nvarchar(200)'),1,2,N'') AS FiresOn,
       LEN(m.definition) AS DefinitionLength
FROM @Cand c JOIN sys.triggers tr ON tr.parent_id=c.ObjectId LEFT JOIN sys.sql_modules m ON m.object_id=tr.object_id
WHERE c.ObjectId IS NOT NULL ORDER BY Candidate,TriggerName;

/* 6. Foreign keys whose child columns are not the leading key of any index. Deleting / moving parent rows scans the child table for each of them.
      Listed for every FK in the database that has at least 1,000 child rows (approximate). */
SELECT QUOTENAME(OBJECT_SCHEMA_NAME(f.parent_object_id))+N'.'+QUOTENAME(OBJECT_NAME(f.parent_object_id)) AS ChildTable,f.name AS ConstraintName,
       QUOTENAME(OBJECT_SCHEMA_NAME(f.referenced_object_id))+N'.'+QUOTENAME(OBJECT_NAME(f.referenced_object_id)) AS ParentTable,
       STUFF((SELECT N', '+pc.name FROM sys.foreign_key_columns k JOIN sys.columns pc ON pc.object_id=k.parent_object_id AND pc.column_id=k.parent_column_id
              WHERE k.constraint_object_id=f.object_id ORDER BY k.constraint_column_id FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS ChildColumns,
       rc.RowCnt AS ChildApproxRows
FROM sys.foreign_keys f
CROSS APPLY (SELECT COUNT(*) AS N FROM sys.foreign_key_columns k WHERE k.constraint_object_id=f.object_id) fc
CROSS APPLY (SELECT ISNULL(SUM(p.row_count),0) AS RowCnt FROM sys.dm_db_partition_stats p WHERE p.object_id=f.parent_object_id AND p.index_id IN(0,1)) rc
WHERE rc.RowCnt>=1000
  AND NOT EXISTS(SELECT 1 FROM sys.indexes i
                 WHERE i.object_id=f.parent_object_id AND i.type>0 AND i.is_hypothetical=0
                   AND (SELECT COUNT(*) FROM sys.foreign_key_columns k
                        JOIN sys.index_columns ic ON ic.object_id=k.parent_object_id AND ic.column_id=k.parent_column_id AND ic.index_id=i.index_id
                             AND ic.is_included_column=0 AND ic.key_ordinal BETWEEN 1 AND fc.N
                        WHERE k.constraint_object_id=f.object_id)=fc.N)
ORDER BY rc.RowCnt DESC,ChildTable,f.name;

/* 7. Surrogate keys that will not last 20 years: identity columns with the share of the type's range already used. */
SELECT TOP (60) QUOTENAME(SCHEMA_NAME(t.schema_id))+N'.'+QUOTENAME(t.name) AS TableName,ic.name AS IdentityColumn,ty.name AS DataType,
       CONVERT(decimal(38,0),ic.last_value) AS LastValue,
       CONVERT(decimal(9,4),CONVERT(decimal(38,6),ic.last_value)*100.0/
            CASE ty.name WHEN 'tinyint' THEN 255 WHEN 'smallint' THEN 32767 WHEN 'int' THEN 2147483647 ELSE 9223372036854775807 END) AS PercentOfRangeUsed
FROM sys.identity_columns ic
JOIN sys.tables t ON t.object_id=ic.object_id
JOIN sys.types ty ON ty.user_type_id=ic.user_type_id
WHERE ic.last_value IS NOT NULL AND ty.name IN('tinyint','smallint','int','bigint')
ORDER BY PercentOfRangeUsed DESC,TableName;

/* 8. LOB / (max) columns on the largest tables: they decide row size and what a copy-based archive costs. */
;WITH sz AS (SELECT p.object_id,SUM(p.reserved_page_count)*8.0/1024 AS ReservedMb FROM sys.dm_db_partition_stats p GROUP BY p.object_id)
SELECT TOP (60) QUOTENAME(SCHEMA_NAME(t.schema_id))+N'.'+QUOTENAME(t.name) AS TableName,CONVERT(decimal(12,2),sz.ReservedMb) AS ReservedMb,
       c.name AS ColumnName,ty.name AS DataType,CASE WHEN c.max_length=-1 THEN N'MAX' ELSE CONVERT(nvarchar(20),c.max_length) END AS MaxLength
FROM sys.tables t
JOIN sz ON sz.object_id=t.object_id
JOIN sys.columns c ON c.object_id=t.object_id
JOIN sys.types ty ON ty.user_type_id=c.user_type_id
WHERE (c.max_length=-1 OR ty.name IN('text','ntext','image','xml')) AND sz.ReservedMb>=1
ORDER BY sz.ReservedMb DESC,TableName,c.column_id;

/* 9. Objects that block or complicate physical moves: schema-bound or indexed views, CDC, change tracking, temporal, replication, memory-optimized. */
SELECT N'SCHEMA_BOUND_VIEW' AS Finding,QUOTENAME(SCHEMA_NAME(v.schema_id))+N'.'+QUOTENAME(v.name) AS ObjectName,N'' AS Detail
FROM sys.views v JOIN sys.sql_modules m ON m.object_id=v.object_id WHERE m.is_schema_bound=1 AND v.is_ms_shipped=0
UNION ALL
SELECT N'INDEXED_VIEW',QUOTENAME(SCHEMA_NAME(v.schema_id))+N'.'+QUOTENAME(v.name),i.name
FROM sys.views v JOIN sys.indexes i ON i.object_id=v.object_id AND i.index_id=1 WHERE v.is_ms_shipped=0
UNION ALL
SELECT N'TABLE_FEATURE',QUOTENAME(SCHEMA_NAME(t.schema_id))+N'.'+QUOTENAME(t.name),
       CONCAT(CASE WHEN t.temporal_type<>0 THEN N'temporal ' ELSE N'' END,CASE WHEN t.is_tracked_by_cdc=1 THEN N'cdc ' ELSE N'' END,
              CASE WHEN t.is_replicated=1 OR t.is_merge_published=1 OR t.is_sync_tran_subscribed=1 THEN N'replication ' ELSE N'' END,
              CASE WHEN t.is_memory_optimized=1 THEN N'memory-optimized ' ELSE N'' END)
FROM sys.tables t
WHERE t.temporal_type<>0 OR t.is_tracked_by_cdc=1 OR t.is_replicated=1 OR t.is_merge_published=1 OR t.is_sync_tran_subscribed=1 OR t.is_memory_optimized=1
UNION ALL
SELECT N'CHANGE_TRACKING',QUOTENAME(SCHEMA_NAME(t.schema_id))+N'.'+QUOTENAME(t.name),N'' FROM sys.change_tracking_tables ct JOIN sys.tables t ON t.object_id=ct.object_id
UNION ALL
SELECT N'DATABASE_OPTION',DB_NAME(),CONCAT(N'is_cdc_enabled=',d.is_cdc_enabled,N'; is_published=',d.is_published,N'; is_subscribed=',d.is_subscribed,N'; is_broker_enabled=',d.is_broker_enabled)
FROM sys.databases d WHERE d.database_id=DB_ID()
ORDER BY Finding,ObjectName;

/* 10. Check constraints and defaults that call user functions on candidates: a copy into another table would not carry the same semantics unless repeated. */
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName) AS Candidate,cc.name AS ConstraintName,N'CHECK' AS Kind,LEFT(cc.definition,300) AS Definition
FROM @Cand c JOIN sys.check_constraints cc ON cc.parent_object_id=c.ObjectId
WHERE c.ObjectId IS NOT NULL AND (CHARINDEX(N'[MES].[',cc.definition)>0 OR CHARINDEX(N'[dbo].[',cc.definition)>0)
UNION ALL
SELECT QUOTENAME(c.SchemaName)+N'.'+QUOTENAME(c.TableName),dc.name,N'DEFAULT',LEFT(dc.definition,300)
FROM @Cand c JOIN sys.default_constraints dc ON dc.parent_object_id=c.ObjectId
WHERE c.ObjectId IS NOT NULL AND (CHARINDEX(N'[MES].[',dc.definition)>0 OR CHARINDEX(N'[dbo].[',dc.definition)>0)
ORDER BY Candidate,Kind,ConstraintName;
