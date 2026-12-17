/*
  Read-only extraction from B7R2 into SyncData staging in FVN_PCTP.
  @DryRun=1 only profiles source tables; @DryRun=0 writes a new immutable staging run.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65010, N'Run this script only in FVN_PCTP.', 1;
IF DB_ID(N'B7R2') IS NULL
    THROW 65011, N'Source database B7R2 is not present on this SQL Server instance.', 1;
IF OBJECT_ID(N'SyncData.Run',N'U') IS NULL OR OBJECT_ID(N'SyncData.SourceRow',N'U') IS NULL
    THROW 65012, N'Apply 001_SyncData_Staging.sql first.', 1;
GO
DECLARE @DryRun bit = 1; -- change to 0 to persist staging only
DECLARE @SiteCode nvarchar(30) = N'VN2W';
DECLARE @WarehouseCode nvarchar(50) = N'40-FG';
DECLARE @RackName nvarchar(50) = N'A0';
DECLARE @RunId uniqueidentifier = NEWID();
IF @DryRun=0
BEGIN
    INSERT SyncData.Run(RunId,SourceDatabase,TargetDatabase,SiteCode,WarehouseCode,RackName,RunMode,RunStatus,Notes)
    VALUES(@RunId,N'B7R2',DB_NAME(),@SiteCode,@WarehouseCode,@RackName,'STAGE','STARTED',
           N'Immutable source snapshot only; no canonical inventory or delivery data posted.');
END;
DECLARE @Tables table (SchemaName sysname, TableName sysname, KeyExpression nvarchar(1000), Required bit);
INSERT @Tables VALUES
(N'dbo',N'STOCKTP',N'CONCAT(ISNULL(CONVERT(nvarchar(200),s.LOT),N''''),N''|'',ISNULL(CONVERT(nvarchar(200),s.PART),N''''))',1),
(N'dbo',N'B20Item',N'CONVERT(nvarchar(200),s.Code)',0),
(N'dbo',N'SlotLot',N'CONVERT(nvarchar(200),s.SlotLotId)',0),
(N'dbo',N'StockHistory',N'CONVERT(nvarchar(200),s.Id)',0),
(N'dbo',N'LUUPHIEUGIAOHANG',N'CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),j.PayloadJson)),2)',0),
(N'dbo',N'LUUDOCQRCODE',N'CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),j.PayloadJson)),2)',0),
(N'dbo',N'Purchase_Order_YMVN',N'CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),j.PayloadJson)),2)',0),
(N'dbo',N'Purchase_Order_HTN',N'CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),j.PayloadJson)),2)',0);

CREATE TABLE #Profile
(
    SourceTable sysname NOT NULL,
    ExistsInSource bit NOT NULL,
    SourceRows bigint NULL,
    ActionTaken varchar(20) NOT NULL
);
DECLARE @schema sysname,@table sysname,@key nvarchar(1000),@required bit,@sql nvarchar(max),@exists bit;
BEGIN TRY
BEGIN TRANSACTION;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT SchemaName,TableName,KeyExpression,Required FROM @Tables;
OPEN c;
FETCH NEXT FROM c INTO @schema,@table,@key,@required;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @exists=CASE WHEN EXISTS
      (SELECT 1 FROM [B7R2].sys.tables t JOIN [B7R2].sys.schemas s ON s.schema_id=t.schema_id
       WHERE s.name=@schema AND t.name=@table) THEN 1 ELSE 0 END;

    IF @exists=0 AND @required=1
        THROW 65013, N'Required legacy source table dbo.STOCKTP is missing from B7R2.', 1;

    IF @exists=1
    BEGIN
        SET @sql=N'INSERT #Profile(SourceTable,ExistsInSource,SourceRows,ActionTaken)
                   SELECT @t,1,COUNT_BIG(*),''PROFILE'' FROM [B7R2].'+QUOTENAME(@schema)+N'.'+QUOTENAME(@table)+N';';
        EXEC sys.sp_executesql @sql,N'@t sysname',@t=@table;

        IF @DryRun=0
        BEGIN
            SET @sql=N'
            INSERT SyncData.SourceRow(RunId,SourceDatabase,SourceSchema,SourceTable,SourceKey,PayloadJson,PayloadHash)
            SELECT @run,N''B7R2'',@schema,@table,'+@key+N',j.PayloadJson,
                   HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),j.PayloadJson))
            FROM [B7R2].'+QUOTENAME(@schema)+N'.'+QUOTENAME(@table)+N' AS s
            CROSS APPLY (SELECT s.* FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) AS j(PayloadJson);';
            EXEC sys.sp_executesql @sql,N'@run uniqueidentifier,@schema sysname,@table sysname',
                 @run=@RunId,@schema=@schema,@table=@table;
            UPDATE #Profile SET ActionTaken='STAGED' WHERE SourceTable=@table;
        END
    END
    ELSE
        INSERT #Profile(SourceTable,ExistsInSource,SourceRows,ActionTaken) VALUES(@table,0,NULL,'OPTIONAL_MISSING');

    FETCH NEXT FROM c INTO @schema,@table,@key,@required;
END
CLOSE c; DEALLOCATE c;

IF @DryRun=0
    UPDATE SyncData.Run SET RunStatus='STAGED',CompletedAtUtc=SYSUTCDATETIME() WHERE RunId=@RunId;
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local','c') >= 0 CLOSE c;
    IF CURSOR_STATUS('local','c') > -3 DEALLOCATE c;
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    IF @DryRun=0
        UPDATE SyncData.Run
           SET RunStatus='FAILED',CompletedAtUtc=SYSUTCDATETIME(),
               Notes=CONCAT(COALESCE(Notes,N''),N' | Extraction failed: ',ERROR_MESSAGE())
         WHERE RunId=@RunId;
    THROW;
END CATCH;

SELECT @DryRun AS DryRun, @RunId AS RunId, SourceTable, ExistsInSource, SourceRows, ActionTaken
FROM #Profile ORDER BY SourceTable;
IF @DryRun=0
    SELECT SourceTable,COUNT_BIG(*) AS StagedRows
    FROM SyncData.SourceRow WHERE RunId=@RunId GROUP BY SourceTable ORDER BY SourceTable;
GO
