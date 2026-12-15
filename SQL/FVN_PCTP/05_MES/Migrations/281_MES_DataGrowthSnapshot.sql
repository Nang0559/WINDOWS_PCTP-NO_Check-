/*
 Migration 281: data growth baseline for the 20-year lifecycle plan. NON-DESTRUCTIVE: creates two small tables, one procedure and one view.
 Every capture stores row count and reserved / data / index MB per user table plus file sizes, so archive and partition decisions are
 made from months of measured growth instead of one snapshot.
   MES.FVN_DataGrowthRun          one row per capture
   MES.FVN_DataGrowthTable        one row per user table per capture
   MES.usp_FVN_DataGrowth_Capture capture now (reads sys.dm_db_partition_stats only)
   MES.vw_FVN_DataGrowthTrend     first vs last capture per table, MB/day and a LINEAR 20-year projection
 Schedule: create a monthly SQL Agent job running  EXEC MES.usp_FVN_DataGrowth_Capture @Note=N'scheduled';
 (the first capture can be run by hand right after this migration). The projection needs two captures at least 7 days apart
 and is a straight line from the last capture; it is a sizing hint, not a forecast.
 THROW 62950-62952. SQL Server 2016 RTM compatible. Re-runnable. Rollback: Rollback/281_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62950,N'Migration 281 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 62951,N'Thiếu MES.FVN_SchemaMigration.',1;
GO
IF OBJECT_ID(N'MES.FVN_DataGrowthRun',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DataGrowthRun
    (
        RunId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DataGrowthRun PRIMARY KEY,
        CapturedAtUtc datetime2(0) NOT NULL CONSTRAINT DF_FVN_DataGrowthRun_At DEFAULT SYSUTCDATETIME(),
        CapturedBy nvarchar(100) NOT NULL,
        ProductVersion nvarchar(50) NULL,
        Edition nvarchar(100) NULL,
        DataFileMB decimal(19,2) NULL,
        LogFileMB decimal(19,2) NULL,
        Note nvarchar(200) NULL
    );
END;
IF OBJECT_ID(N'MES.FVN_DataGrowthTable',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DataGrowthTable
    (
        RunId int NOT NULL,
        SchemaName sysname NOT NULL,
        TableName sysname NOT NULL,
        RowCnt bigint NOT NULL,
        ReservedMB decimal(19,2) NOT NULL,
        DataMB decimal(19,2) NOT NULL,
        IndexMB decimal(19,2) NOT NULL,
        CONSTRAINT PK_FVN_DataGrowthTable PRIMARY KEY (RunId,SchemaName,TableName),
        CONSTRAINT FK_FVN_DataGrowthTable_Run FOREIGN KEY (RunId) REFERENCES MES.FVN_DataGrowthRun(RunId)
    );
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_DataGrowth_Capture',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DataGrowth_Capture AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DataGrowth_Capture
    @Note nvarchar(200)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @RunId int;
        INSERT MES.FVN_DataGrowthRun(CapturedBy,ProductVersion,Edition,DataFileMB,LogFileMB,Note)
        SELECT SUSER_SNAME(),
               CONVERT(nvarchar(50),SERVERPROPERTY('ProductVersion')),
               CONVERT(nvarchar(100),SERVERPROPERTY('Edition')),
               (SELECT SUM(CONVERT(decimal(19,2),size))*8/1024.0 FROM sys.database_files WHERE type=0),
               (SELECT SUM(CONVERT(decimal(19,2),size))*8/1024.0 FROM sys.database_files WHERE type=1),
               @Note;
        SET @RunId=SCOPE_IDENTITY();

        INSERT MES.FVN_DataGrowthTable(RunId,SchemaName,TableName,RowCnt,ReservedMB,DataMB,IndexMB)
        SELECT @RunId,s.name,t.name,
               SUM(CASE WHEN ps.index_id IN(0,1) THEN ps.row_count ELSE 0 END),
               SUM(CONVERT(decimal(19,2),ps.reserved_page_count))*8/1024.0,
               SUM(CASE WHEN ps.index_id IN(0,1)
                        THEN CONVERT(decimal(19,2),ps.in_row_data_page_count+ps.lob_used_page_count+ps.row_overflow_used_page_count)
                        ELSE 0 END)*8/1024.0,
               SUM(CASE WHEN ps.index_id>1 THEN CONVERT(decimal(19,2),ps.used_page_count) ELSE 0 END)*8/1024.0
        FROM sys.tables t
        JOIN sys.schemas s ON s.schema_id=t.schema_id
        JOIN sys.dm_db_partition_stats ps ON ps.object_id=t.object_id
        WHERE t.is_ms_shipped=0
        GROUP BY s.name,t.name;
        COMMIT TRANSACTION;

        SELECT r.RunId,r.CapturedAtUtc,r.DataFileMB,r.LogFileMB,
               (SELECT COUNT(*) FROM MES.FVN_DataGrowthTable g WHERE g.RunId=r.RunId) AS TablesCaptured,
               (SELECT SUM(g.ReservedMB) FROM MES.FVN_DataGrowthTable g WHERE g.RunId=r.RunId) AS TotalReservedMB
        FROM MES.FVN_DataGrowthRun r WHERE r.RunId=@RunId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_DataGrowthTrend',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_DataGrowthTrend;
GO
CREATE VIEW MES.vw_FVN_DataGrowthTrend
AS
WITH x AS
(
    SELECT g.SchemaName,g.TableName,r.RunId,r.CapturedAtUtc,g.RowCnt,g.ReservedMB,
           ROW_NUMBER() OVER(PARTITION BY g.SchemaName,g.TableName ORDER BY r.CapturedAtUtc ASC,r.RunId ASC)  AS rnFirst,
           ROW_NUMBER() OVER(PARTITION BY g.SchemaName,g.TableName ORDER BY r.CapturedAtUtc DESC,r.RunId DESC) AS rnLast,
           COUNT(*) OVER(PARTITION BY g.SchemaName,g.TableName) AS Captures
    FROM MES.FVN_DataGrowthTable g
    JOIN MES.FVN_DataGrowthRun r ON r.RunId=g.RunId
)
SELECT f.SchemaName,f.TableName,f.Captures,
       f.CapturedAtUtc AS FirstCapturedAtUtc,l.CapturedAtUtc AS LastCapturedAtUtc,
       DATEDIFF(DAY,f.CapturedAtUtc,l.CapturedAtUtc) AS SpanDays,
       f.RowCnt AS FirstRows,l.RowCnt AS LastRows,
       f.ReservedMB AS FirstReservedMB,l.ReservedMB AS LastReservedMB,
       CASE WHEN DATEDIFF(DAY,f.CapturedAtUtc,l.CapturedAtUtc)>=7
            THEN CONVERT(decimal(19,4),(l.ReservedMB-f.ReservedMB)/DATEDIFF(DAY,f.CapturedAtUtc,l.CapturedAtUtc)) END AS ReservedMBPerDay,
       CASE WHEN DATEDIFF(DAY,f.CapturedAtUtc,l.CapturedAtUtc)>=7
            THEN CONVERT(decimal(19,1),l.ReservedMB+(l.ReservedMB-f.ReservedMB)/DATEDIFF(DAY,f.CapturedAtUtc,l.CapturedAtUtc)*365.25*20) END AS LinearProjectionReservedMBIn20Years
FROM x f
JOIN x l ON l.SchemaName=f.SchemaName AND l.TableName=f.TableName AND l.rnLast=1
WHERE f.rnFirst=1;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='281')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('281',N'Data growth snapshot for the 20-year lifecycle baseline');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='281';
GO
