/*
 Data Lifecycle data profile for FVN_PCTP.
 READ-ONLY diagnostic. No DDL, DML, cleanup, locks held beyond normal read statements,
 or changes to application data.
 SQL Server 2016 / compatibility level 130.
 Run after DataLifecycle_SchemaAudit.sql. Capture ALL result sets.
 Gợi ý sqlcmd: dùng -W (bỏ đệm khoảng trắng) để kết quả không quá rộng khi dán/gửi lại.
 Large-table scans are limited to the explicit candidate tables below; review during
 a low-traffic window if the database has grown materially since the last audit.
*/
SET NOCOUNT ON;
SET ANSI_WARNINGS OFF;   -- bỏ cảnh báo "Null value is eliminated by an aggregate" của MIN/MAX trên bảng rỗng
SET DEADLOCK_PRIORITY LOW;
SET LOCK_TIMEOUT 5000;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 63800, N'Data Lifecycle profile must run in FVN_PCTP.', 1;

DECLARE @AsOfUtc datetime2(7) = SYSUTCDATETIME();

SELECT
    DB_NAME() AS DatabaseName,
    @AsOfUtc AS ProfiledAtUtc,
    CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')) AS ProductVersion,
    CONVERT(nvarchar(128), SERVERPROPERTY('Edition')) AS Edition,
    d.compatibility_level,
    N'READ_ONLY' AS ExecutionMode
FROM sys.databases AS d
WHERE d.database_id = DB_ID();

-------------------------------------------------------------------------------
-- 1. Explicit candidate inventory. Missing candidates are reported, not errors.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'tempdb..#Candidates', N'U') IS NOT NULL
    DROP TABLE #Candidates;

CREATE TABLE #Candidates
(
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    DateColumn sysname NOT NULL,
    DateMeaning nvarchar(80) NOT NULL,
    ProfileYear bit NOT NULL
);

INSERT #Candidates(SchemaName,TableName,DateColumn,DateMeaning,ProfileYear)
VALUES
(N'MES',N'FVN_InventoryTransaction',N'TransactionAtUtc',N'Business stock movement time',1),
(N'MES',N'FVN_InventoryTransaction',N'CreatedAtUtc',N'Database row creation time',1),
(N'MES',N'FVN_MaterialExecutionEvent',N'EventAtUtc',N'Production material event time',1),
(N'MES',N'FVN_MaterialExecutionEvent',N'CreatedAtUtc',N'Database row creation time',1),
(N'MES',N'FVN_DeliveryScan',N'ScannedAtUtc',N'Physical QR scan time',1),
(N'MES',N'FVN_DeliveryAllocation',N'CreatedAtUtc',N'Allocation row creation time',1),
(N'MES',N'FVN_DeliveryAllocation',N'PostedAtUtc',N'Allocation posting time; validate business semantics',1),
(N'MES',N'FVN_DeliverySession',N'SessionDate',N'Business session date',1),
(N'MES',N'FVN_DeliverySession',N'CreatedAtUtc',N'Session creation time',1),
(N'MES',N'FVN_DeliverySession',N'ClosedAtUtc',N'Session close time',1),
(N'MES',N'FVN_DeliverySessionLine',N'DueAt',N'Business due time',1),
(N'MES',N'FVN_DeliverySessionLine',N'CreatedAtUtc',N'Line creation time',1),
(N'dbo',N'FVN_StockHistory',N'Date',N'Legacy stock history business date',1),
(N'dbo',N'FVN_InspectionLog',N'CheckedAt',N'Inspection time',1),
(N'IFS',N'FVN_SyncStageRow',N'StagedAtUtc',N'IFS extraction/staging time',1),
(N'IFS',N'FVN_SyncBatch',N'StartedAtUtc',N'IFS sync batch start time',1),
(N'IFS',N'FVN_SyncBatch',N'CompletedAtUtc',N'IFS sync batch completion time',1),
(N'MES',N'FVN_MaterialLot',N'CreatedAtUtc',N'LOT identity creation time',1),
(N'MES',N'FVN_ProductionLot',N'ProducedAtUtc',N'Production LOT recorded time',1),
(N'MES',N'FVN_ProductionOperationExecution',N'CompletedAtUtc',N'Operation completion time',1),
(N'MES',N'FVN_HandlingUnit',N'CreatedAtUtc',N'Handling unit (carton/pallet) creation time',1),
(N'MES',N'FVN_HandlingUnitSplitMerge',N'CreatedAtUtc',N'Handling unit split/merge time',1),
(N'MES',N'FVN_ProductionOutputPalletVoucher',N'CreatedAtUtc',N'Pallet voucher creation time',1),
(N'MES',N'FVN_CustomerOrderPartRequest',N'CreatedAtUtc',N'Customer-order PART request creation time',1);

IF OBJECT_ID(N'tempdb..#DateProfile', N'U') IS NOT NULL
    DROP TABLE #DateProfile;

CREATE TABLE #DateProfile
(
    SchemaName sysname,
    TableName sysname,
    DateColumn sysname,
    DateMeaning nvarchar(80),
    TotalRows bigint,
    NullDateRows bigint,
    MinDateUtc datetime2(7),
    MaxDateUtc datetime2(7),
    FutureMoreThanOneDayRows bigint,
    Before2000Rows bigint
);

IF OBJECT_ID(N'tempdb..#YearProfile', N'U') IS NOT NULL
    DROP TABLE #YearProfile;

CREATE TABLE #YearProfile
(
    SchemaName sysname,
    TableName sysname,
    DateColumn sysname,
    YearNumber int,
    RowsInYear bigint
);

IF OBJECT_ID(N'tempdb..#AgeProfile', N'U') IS NOT NULL
    DROP TABLE #AgeProfile;

CREATE TABLE #AgeProfile
(
    SchemaName sysname,
    TableName sysname,
    DateColumn sysname,
    TotalRows bigint,
    Age0to7Days bigint,
    Age8to30Days bigint,
    Age31to90Days bigint,
    Age91to365Days bigint,
    AgeOver365Days bigint,
    NullDateRows bigint,
    FutureMoreThanOneDayRows bigint
);

IF OBJECT_ID(N'tempdb..#MonthProfile', N'U') IS NOT NULL
    DROP TABLE #MonthProfile;

CREATE TABLE #MonthProfile
(
    SchemaName sysname,
    TableName sysname,
    DateColumn sysname,
    YearNumber int,
    MonthNumber int,
    RowsInMonth bigint
);

IF OBJECT_ID(N'tempdb..#MissingCandidates', N'U') IS NOT NULL
    DROP TABLE #MissingCandidates;

CREATE TABLE #MissingCandidates
(
    SchemaName sysname,
    TableName sysname,
    DateColumn sysname,
    Reason nvarchar(200)
);

DECLARE
    @SchemaName sysname,
    @TableName sysname,
    @DateColumn sysname,
    @DateMeaning nvarchar(80),
    @ObjectId int,
    @Sql nvarchar(max);

DECLARE CandidateCursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT SchemaName,TableName,DateColumn,DateMeaning
    FROM #Candidates
    ORDER BY SchemaName,TableName,DateColumn;

OPEN CandidateCursor;
FETCH NEXT FROM CandidateCursor INTO @SchemaName,@TableName,@DateColumn,@DateMeaning;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ObjectId = OBJECT_ID(QUOTENAME(@SchemaName)+N'.'+QUOTENAME(@TableName),N'U');

    IF @ObjectId IS NULL
       OR COL_LENGTH(QUOTENAME(@SchemaName)+N'.'+QUOTENAME(@TableName),@DateColumn) IS NULL
    BEGIN
        INSERT #MissingCandidates VALUES
        (@SchemaName,@TableName,@DateColumn,
         CASE WHEN @ObjectId IS NULL THEN N'Table not found' ELSE N'Column not found' END);
    END
    ELSE
    BEGIN
        SET @Sql = N'
        INSERT #DateProfile
        (SchemaName,TableName,DateColumn,DateMeaning,TotalRows,NullDateRows,
         MinDateUtc,MaxDateUtc,FutureMoreThanOneDayRows,Before2000Rows)
        SELECT @pSchema,@pTable,@pColumn,@pMeaning,
               COUNT_BIG(*),
               SUM(CASE WHEN ' + QUOTENAME(@DateColumn) + N' IS NULL THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               MIN(TRY_CONVERT(datetime2(7),' + QUOTENAME(@DateColumn) + N')),
               MAX(TRY_CONVERT(datetime2(7),' + QUOTENAME(@DateColumn) + N')),
               SUM(CASE WHEN ' + QUOTENAME(@DateColumn) + N' > DATEADD(day,1,@pAsOf) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN ' + QUOTENAME(@DateColumn) + N' < CONVERT(datetime2(7),''20000101'',112) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END)
        FROM ' + QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@TableName) + N';';

        EXEC sys.sp_executesql @Sql,
          N'@pSchema sysname,@pTable sysname,@pColumn sysname,@pMeaning nvarchar(80),@pAsOf datetime2(7)',
          @pSchema=@SchemaName,@pTable=@TableName,@pColumn=@DateColumn,@pMeaning=@DateMeaning,@pAsOf=@AsOfUtc;

        SET @Sql = N'
        INSERT #YearProfile(SchemaName,TableName,DateColumn,YearNumber,RowsInYear)
        SELECT @pSchema,@pTable,@pColumn,
               DATEPART(year,' + QUOTENAME(@DateColumn) + N'),COUNT_BIG(*)
        FROM ' + QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@TableName) + N'
        WHERE ' + QUOTENAME(@DateColumn) + N' IS NOT NULL
        GROUP BY DATEPART(year,' + QUOTENAME(@DateColumn) + N');';

        EXEC sys.sp_executesql @Sql,
          N'@pSchema sysname,@pTable sysname,@pColumn sysname',
          @pSchema=@SchemaName,@pTable=@TableName,@pColumn=@DateColumn;

        -- Age buckets relative to the profile time (rows are never changed).
        SET @Sql = N'
        INSERT #AgeProfile(SchemaName,TableName,DateColumn,TotalRows,Age0to7Days,Age8to30Days,
                           Age31to90Days,Age91to365Days,AgeOver365Days,NullDateRows,FutureMoreThanOneDayRows)
        SELECT @pSchema,@pTable,@pColumn,COUNT_BIG(*),
               SUM(CASE WHEN D IS NOT NULL AND D<=DATEADD(day,1,@pAsOf) AND D>=DATEADD(day,-7,@pAsOf)   THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D<DATEADD(day,-7,@pAsOf)   AND D>=DATEADD(day,-30,@pAsOf)  THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D<DATEADD(day,-30,@pAsOf)  AND D>=DATEADD(day,-90,@pAsOf)  THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D<DATEADD(day,-90,@pAsOf)  AND D>=DATEADD(day,-365,@pAsOf) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D<DATEADD(day,-365,@pAsOf) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D IS NULL THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END),
               SUM(CASE WHEN D>DATEADD(day,1,@pAsOf) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END)
        FROM (SELECT TRY_CONVERT(datetime2(7),' + QUOTENAME(@DateColumn) + N') AS D
              FROM ' + QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@TableName) + N') AS x;';

        EXEC sys.sp_executesql @Sql,
          N'@pSchema sysname,@pTable sysname,@pColumn sysname,@pAsOf datetime2(7)',
          @pSchema=@SchemaName,@pTable=@TableName,@pColumn=@DateColumn,@pAsOf=@AsOfUtc;

        -- Month distribution of the last 24 months: a year bucket is meaningless while all data is in one year.
        SET @Sql = N'
        INSERT #MonthProfile(SchemaName,TableName,DateColumn,YearNumber,MonthNumber,RowsInMonth)
        SELECT @pSchema,@pTable,@pColumn,DATEPART(year,' + QUOTENAME(@DateColumn) + N'),
               DATEPART(month,' + QUOTENAME(@DateColumn) + N'),COUNT_BIG(*)
        FROM ' + QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@TableName) + N'
        WHERE ' + QUOTENAME(@DateColumn) + N' >= DATEADD(month,-24,@pAsOf)
        GROUP BY DATEPART(year,' + QUOTENAME(@DateColumn) + N'),DATEPART(month,' + QUOTENAME(@DateColumn) + N');';

        EXEC sys.sp_executesql @Sql,
          N'@pSchema sysname,@pTable sysname,@pColumn sysname,@pAsOf datetime2(7)',
          @pSchema=@SchemaName,@pTable=@TableName,@pColumn=@DateColumn,@pAsOf=@AsOfUtc;
    END;

    FETCH NEXT FROM CandidateCursor INTO @SchemaName,@TableName,@DateColumn,@DateMeaning;
END;

CLOSE CandidateCursor;
DEALLOCATE CandidateCursor;

SELECT * FROM #DateProfile ORDER BY SchemaName,TableName,DateColumn;
SELECT * FROM #YearProfile ORDER BY SchemaName,TableName,DateColumn,YearNumber;
SELECT * FROM #AgeProfile WHERE TotalRows>0 ORDER BY SchemaName,TableName,DateColumn;
SELECT * FROM #MonthProfile ORDER BY SchemaName,TableName,DateColumn,YearNumber,MonthNumber;
-- Bảng/cột có 0 dòng (không có gì để đo): liệt kê một lần thay vì lặp ở từng result set.
SELECT SchemaName,TableName,DateColumn FROM #AgeProfile WHERE TotalRows=0 ORDER BY SchemaName,TableName,DateColumn;
SELECT * FROM #MissingCandidates ORDER BY SchemaName,TableName,DateColumn;

-------------------------------------------------------------------------------
-- 2. Inventory ledger distribution and data-quality checks.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NOT NULL
BEGIN
    SELECT SiteCode,MovementType,COUNT_BIG(*) AS TransactionCount,
           SUM(Quantity) AS TotalQuantity,
           MIN(TransactionAtUtc) AS FirstTransactionAtUtc,
           MAX(TransactionAtUtc) AS LastTransactionAtUtc,
           SUM(CASE WHEN TransactionAtUtc > DATEADD(day,1,@AsOfUtc) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS FutureTimestampRows,
           SUM(CASE WHEN Quantity <= 0 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS NonPositiveQuantityRows,
           SUM(CASE WHEN IdempotencyKey IS NULL OR LTRIM(RTRIM(IdempotencyKey))=N'' THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS EmptyIdempotencyRows
    FROM MES.FVN_InventoryTransaction
    GROUP BY SiteCode,MovementType
    ORDER BY SiteCode,MovementType;

    SELECT SiteCode,PartNo,COUNT_BIG(*) AS TransactionCount,
           COUNT(DISTINCT MaterialLotId) AS DistinctLotCount,
           MIN(TransactionAtUtc) AS FirstTransactionAtUtc,
           MAX(TransactionAtUtc) AS LastTransactionAtUtc,
           SUM(Quantity) AS TotalQuantity
    FROM MES.FVN_InventoryTransaction
    GROUP BY SiteCode,PartNo
    ORDER BY TransactionCount DESC,SiteCode,PartNo;

    SELECT
        COUNT_BIG(*) AS TotalTransactions,
        SUM(CASE WHEN SiteCode IS NULL OR LTRIM(RTRIM(SiteCode))=N'' THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS MissingSiteRows,
        SUM(CASE WHEN PartNo IS NULL OR LTRIM(RTRIM(PartNo))=N'' THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS MissingPartRows,
        SUM(CASE WHEN MaterialLotId IS NULL THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS MissingLotRows,
        SUM(CASE WHEN TransactionAtUtc IS NULL THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS MissingBusinessTimeRows,
        SUM(CASE WHEN CreatedAtUtc IS NULL THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS MissingCreatedTimeRows,
        SUM(CASE WHEN TransactionAtUtc > DATEADD(day,1,@AsOfUtc) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS FutureBusinessTimeRows,
        SUM(CASE WHEN TransactionAtUtc < CONVERT(datetime2(7),'20000101',112) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS Pre2000BusinessTimeRows
    FROM MES.FVN_InventoryTransaction;
END;

-------------------------------------------------------------------------------
-- 3. LOT identity and date consistency. No LOT rows are changed.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
BEGIN
    SELECT SiteCode,LotType,LotStatus,COUNT_BIG(*) AS LotCount,
           MIN(CreatedAtUtc) AS FirstCreatedAtUtc,MAX(CreatedAtUtc) AS LastCreatedAtUtc,
           SUM(CASE WHEN ManufacturedDate IS NOT NULL AND ExpiryDate IS NOT NULL
                         AND ExpiryDate < ManufacturedDate
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ExpiryBeforeManufactureRows,
           SUM(CASE WHEN CreatedAtUtc > DATEADD(day,1,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS FutureCreatedRows
    FROM MES.FVN_MaterialLot
    GROUP BY SiteCode,LotType,LotStatus
    ORDER BY SiteCode,LotType,LotStatus;

    SELECT COUNT_BIG(*) AS TotalLots,
           SUM(CASE WHEN LotNo IS NULL OR LTRIM(RTRIM(LotNo))=N'' THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS EmptyLotNoRows,
           SUM(CASE WHEN ManufacturedDate IS NOT NULL AND ExpiryDate IS NOT NULL
                         AND ExpiryDate < ManufacturedDate
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS InvalidDateOrderRows
    FROM MES.FVN_MaterialLot;
END;

-------------------------------------------------------------------------------
-- 4. IFS staging lifecycle by batch state and entity.
-- Batch and stage rows are retained; this section only measures age and volume.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'IFS.FVN_SyncBatch',N'U') IS NOT NULL
BEGIN
    SELECT Status,SyncMode,COUNT_BIG(*) AS BatchCount,
           MIN(StartedAtUtc) AS OldestBatchStartUtc,
           MAX(StartedAtUtc) AS NewestBatchStartUtc,
           MIN(CompletedAtUtc) AS FirstCompletionUtc,
           MAX(CompletedAtUtc) AS LastCompletionUtc,
           SUM(CASE WHEN Status IN('RUNNING','STAGED')
                         AND StartedAtUtc < DATEADD(day,-1,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ActiveOrStagedOlderThanOneDay
    FROM IFS.FVN_SyncBatch
    GROUP BY Status,SyncMode
    ORDER BY Status,SyncMode;

    SELECT SyncBatchId,Status,SyncMode,StartedAtUtc,CompletedAtUtc,
           DATEDIFF(hour,StartedAtUtc,COALESCE(CompletedAtUtc,@AsOfUtc)) AS AgeHours,
           SelectedEntities
    FROM IFS.FVN_SyncBatch
    ORDER BY StartedAtUtc DESC,SyncBatchId DESC;
END;

IF OBJECT_ID(N'IFS.FVN_SyncStageRow',N'U') IS NOT NULL
BEGIN
    SELECT b.Status,b.SyncMode,s.EntityName,
           COUNT_BIG(*) AS StageRows,
           MIN(s.StagedAtUtc) AS FirstStagedAtUtc,
           MAX(s.StagedAtUtc) AS LastStagedAtUtc,
           SUM(CASE WHEN s.StagedAtUtc < DATEADD(day,-30,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS OlderThan30Days,
           SUM(CASE WHEN s.StagedAtUtc < DATEADD(day,-90,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS OlderThan90Days,
           SUM(CASE WHEN b.Status IN('RUNNING','STAGED')
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS RowsInActiveOrStagedBatches
    FROM IFS.FVN_SyncStageRow AS s
    INNER JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId=s.SyncBatchId
    GROUP BY b.Status,b.SyncMode,s.EntityName
    ORDER BY b.Status,b.SyncMode,s.EntityName;

    SELECT b.SyncBatchId,b.Status,b.SyncMode,b.StartedAtUtc,b.CompletedAtUtc,
           s.EntityName,COUNT_BIG(*) AS StageRows,
           MIN(s.StagedAtUtc) AS FirstStagedAtUtc,
           MAX(s.StagedAtUtc) AS LastStagedAtUtc
    FROM IFS.FVN_SyncStageRow AS s
    INNER JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId=s.SyncBatchId
    GROUP BY b.SyncBatchId,b.Status,b.SyncMode,b.StartedAtUtc,b.CompletedAtUtc,s.EntityName
    ORDER BY b.StartedAtUtc DESC,b.SyncBatchId DESC,s.EntityName;

    SELECT
        COUNT_BIG(*) AS TotalStageRows,
        SUM(CASE WHEN s.PayloadJson IS NULL OR ISJSON(s.PayloadJson)<>1
                 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS InvalidJsonRows,
        SUM(CASE WHEN s.SourceHash IS NULL OR DATALENGTH(s.SourceHash)<>32
                 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS InvalidSourceHashRows,
        SUM(CASE WHEN s.StagedAtUtc > DATEADD(day,1,@AsOfUtc)
                 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS FutureStagedAtRows
    FROM IFS.FVN_SyncStageRow AS s;
END;

-------------------------------------------------------------------------------
-- 4.1 IFS sync errors. Error evidence may have a different retention class
-- from raw staging payloads; measure it separately before proposing cleanup.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'IFS.FVN_SyncError',N'U') IS NOT NULL
BEGIN
    SELECT EntityName,ErrorCode,COUNT_BIG(*) AS ErrorCount,
           MIN(LoggedAtUtc) AS FirstLoggedAtUtc,
           MAX(LoggedAtUtc) AS LastLoggedAtUtc,
           SUM(CASE WHEN LoggedAtUtc < DATEADD(day,-30,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS OlderThan30Days,
           SUM(CASE WHEN LoggedAtUtc < DATEADD(day,-90,@AsOfUtc)
                    THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS OlderThan90Days
    FROM IFS.FVN_SyncError
    GROUP BY EntityName,ErrorCode
    ORDER BY ErrorCount DESC,EntityName,ErrorCode;

    SELECT b.Status,COUNT_BIG(*) AS ErrorRows,
           MIN(e.LoggedAtUtc) AS FirstLoggedAtUtc,
           MAX(e.LoggedAtUtc) AS LastLoggedAtUtc
    FROM IFS.FVN_SyncError AS e
    INNER JOIN IFS.FVN_SyncBatch AS b ON b.SyncBatchId=e.SyncBatchId
    GROUP BY b.Status
    ORDER BY b.Status;
END;

-------------------------------------------------------------------------------
-- 5. Duplicate source business keys inside a batch. This is a diagnostic only.
-- Entity-specific nullable key columns reflect the shared generic staging row.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'IFS.FVN_SyncStageRow',N'U') IS NOT NULL
BEGIN
    SELECT SyncBatchId,EntityName,SiteCode,PartNo,EngChgLevel,BomTypeDb,
           AlternativeNo,LineItemNo,COUNT_BIG(*) AS DuplicateRows
    FROM IFS.FVN_SyncStageRow
    GROUP BY SyncBatchId,EntityName,SiteCode,PartNo,EngChgLevel,BomTypeDb,
             AlternativeNo,LineItemNo
    HAVING COUNT_BIG(*)>1
    ORDER BY DuplicateRows DESC,SyncBatchId,EntityName;
END;

-------------------------------------------------------------------------------
-- 6. Balance-vs-ledger reconciliation signals. Not a full stock reconciliation:
-- movement sign/location semantics and opening balances must be applied separately.
-------------------------------------------------------------------------------
IF OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NOT NULL
BEGIN
    SELECT SiteCode,COUNT_BIG(*) AS BalanceRows,
           COUNT(DISTINCT PartNo) AS DistinctParts,
           COUNT(DISTINCT MaterialLotId) AS DistinctLots,
           SUM(OnHandQty) AS TotalOnHandQty,
           SUM(ReservedQty) AS TotalReservedQty,
           SUM(CASE WHEN ReservedQty>OnHandQty THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS OverReservedRows,
           SUM(CASE WHEN OnHandQty<0 OR ReservedQty<0 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS NegativeQtyRows
    FROM MES.FVN_InventoryBalance
    GROUP BY SiteCode
    ORDER BY SiteCode;
END;

-------------------------------------------------------------------------------
-- 7. Read-only execution completion marker.
-------------------------------------------------------------------------------
SELECT N'READ_ONLY: no schema or business data was changed.' AS ProfileResult,
       @AsOfUtc AS ProfiledAtUtc;
GO
