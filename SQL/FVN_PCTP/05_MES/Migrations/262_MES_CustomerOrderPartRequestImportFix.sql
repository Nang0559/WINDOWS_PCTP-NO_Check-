/*
 Migration 262: fixes to the customer-order PART request import (supersedes the procedure body of 260).
 Migration 260 is NOT edited; it may already be applied. This migration:
  1. Creates MES.FVN_CustomerOrderPartRequestNoSeq BEFORE the procedure that uses it.
  2. Adds CustomerPartNo / CatalogNo / UpdatedAtUtc / UpdatedBy to MES.FVN_CustomerOrderPartRequest.
     PartNo of a request now always holds the PRODUCTION (stock) part; the customer code is kept in CustomerPartNo.
  3. Creates MES.FVN_CustomerOrderImportCheck: one row per order line per import run ("Kết quả kiểm tra").
  4. Replaces MES.usp_FVN_CustomerOrderPartRequest_Import:
     - skips delivered order lines (IsDelivered=1); the order table MUST have IsDelivered (THROW 62025 otherwise);
     - resolves the customer code with MES.fn_FVN_StockPartCandidates (same function as the delivery QR gate),
       never TOP 1; only exactly one stock part with QtyConversion=NONE and an active PART->FG rule creates a request;
     - re-import UPDATEs an existing REQUESTED line (qty / part / slot); PARTIAL/ISSUED lines are never changed
       silently (CHANGE_BLOCKED); source lines that disappeared or were delivered cancel REQUESTED requests
       and report PARTIAL ones (ORPHAN_BLOCKED);
     - runs in one transaction; result rows are written to the check table and a per-code summary is returned.
 Result codes: CREATED, UPDATED, UNCHANGED, CHANGE_BLOCKED, CANCELLED_EXISTS, NO_RULE, CODE_NOT_FOUND,
               MULTIPLE_STOCK_PART, QTY_CONVERSION, INVALID_ROW, CANCELLED_SOURCE_REMOVED, ORPHAN_BLOCKED.
 Apply after 261 (needs 102/177 for MES.fn_FVN_StockPartCandidates). SQL Server 2016 RTM. No CREATE OR ALTER.
 Not executed on SQL Server by the author.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62200,N'Migration 262 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 62201,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='261')
    THROW 62202,N'Cần áp dụng migration 260 và 261 trước migration 262.',1;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequest',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_CustomerOrderPartSupplyRule',N'U') IS NULL
    THROW 62203,N'Thiếu bảng của migration 260.',1;
IF OBJECT_ID(N'MES.fn_FVN_StockPartCandidates',N'IF') IS NULL
    THROW 62204,N'Thiếu MES.fn_FVN_StockPartCandidates (migration 102/177).',1;
GO
/* 1. Sequence first, so the procedure below never references a missing object. Re-run never resets numbering. */
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestNoSeq',N'SO') IS NULL
    EXEC(N'CREATE SEQUENCE MES.FVN_CustomerOrderPartRequestNoSeq AS bigint START WITH 1 INCREMENT BY 1;');
GO
/* 2. Request columns. Legacy 260 requests were matched on PartNo = rule PartNo, so CustomerPartNo is back-filled from PartNo. */
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'CustomerPartNo') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD CustomerPartNo nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'CatalogNo') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD CatalogNo nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'UpdatedAtUtc') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD UpdatedAtUtc datetime2(3) NULL;
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'UpdatedBy') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD UpdatedBy nvarchar(100) NULL;
GO
UPDATE MES.FVN_CustomerOrderPartRequest SET CustomerPartNo=PartNo WHERE CustomerPartNo IS NULL;
GO
/* 3. Check / history table. */
IF OBJECT_ID(N'MES.FVN_CustomerOrderImportCheck',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_CustomerOrderImportCheck
    (
        CheckId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderImportCheck PRIMARY KEY,
        BatchId uniqueidentifier NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(30) NOT NULL,
        SourceTableName sysname NOT NULL,
        SourceRowId bigint NOT NULL,
        OrderNo nvarchar(100) NULL,
        CustomerPartNo nvarchar(100) NULL,
        CatalogNo nvarchar(100) NULL,
        StockPartNo nvarchar(100) NULL,
        Qty decimal(19,6) NULL,
        ResultCode varchar(30) NOT NULL,
        [Message] nvarchar(400) NULL,
        RequestNo nvarchar(50) NULL,
        CheckedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerOrderImportCheck_At DEFAULT(SYSUTCDATETIME()),
        CheckedBy nvarchar(100) NOT NULL
    );
    CREATE INDEX IX_FVN_CustomerOrderImportCheck_Batch ON MES.FVN_CustomerOrderImportCheck(BatchId);
    CREATE INDEX IX_FVN_CustomerOrderImportCheck_Scope
        ON MES.FVN_CustomerOrderImportCheck(SiteCode,CustomerNo,SourceTableName,CheckedAtUtc DESC);
END;
GO
/* 4. Import procedure. */
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Import
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@OrderTableName sysname,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @OrderTableName=NULLIF(LTRIM(RTRIM(ISNULL(@OrderTableName,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @SiteCode=N'' OR @CustomerNo IS NULL OR @OrderTableName IS NULL OR @ActorCode IS NULL
        THROW 62020,N'Site, Customer, OrderTable và Actor là bắt buộc.',1;
    IF @OrderTableName LIKE N'%[^A-Za-z0-9_]%' OR LEFT(@OrderTableName,1) LIKE N'[0-9]'
        THROW 62021,N'Tên OrderTable không hợp lệ.',1;
    DECLARE @ObjectId int=OBJECT_ID(N'dbo.'+QUOTENAME(@OrderTableName),N'U');
    IF @ObjectId IS NULL
        THROW 62022,N'Không tìm thấy bảng đơn hàng dbo được cấu hình.',1;
    IF EXISTS(SELECT v.ColumnName FROM (VALUES(N'SourceRowId'),(N'Oder_no'),(N'Part_no'),(N'Slgiao')) v(ColumnName)
              LEFT JOIN sys.columns c ON c.object_id=@ObjectId AND c.name=v.ColumnName
              WHERE c.column_id IS NULL)
        THROW 62023,N'OrderTable phải theo contract migration 152/261: SourceRowId, Oder_no, Part_no, Slgiao.',1;
    IF NOT EXISTS(SELECT 1 FROM sys.columns WHERE object_id=@ObjectId AND name=N'IsDelivered')
        THROW 62025,N'OrderTable chưa có cột IsDelivered nên không biết dòng nào đã giao; chạy PCTP_OrderTables_AddIsDelivered.sql trước.',1;

    DECLARE @BatchId uniqueidentifier=NEWID();
    DECLARE @Today date=CONVERT(date,SYSUTCDATETIME());

    CREATE TABLE #Work
    (
        SourceRowId bigint NOT NULL PRIMARY KEY,
        OrderNo nvarchar(100) NULL,
        CustomerPartNo nvarchar(100) NOT NULL,
        Qty decimal(19,6) NULL,
        CandidateCount int NOT NULL CONSTRAINT DF_w_cnt DEFAULT(0),
        StockPartNo nvarchar(100) NULL,
        CatalogNo nvarchar(100) NULL,
        ConvSeverity int NOT NULL CONSTRAINT DF_w_conv DEFAULT(0),
        DestinationSlotId int NULL,
        ResultCode varchar(30) NULL,
        [Message] nvarchar(400) NULL
    );
    /* Delivered lines are not part of the work set. */
    DECLARE @sql nvarchar(max)=N'
        INSERT #Work(SourceRowId,OrderNo,CustomerPartNo,Qty)
        SELECT SourceRowId,
               NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),Oder_no))),N''''),
               LTRIM(RTRIM(CONVERT(nvarchar(100),Part_no))),
               TRY_CONVERT(decimal(19,6),Slgiao)
        FROM dbo.'+QUOTENAME(@OrderTableName)+N'
        WHERE ISNULL(IsDelivered,0)=0
          AND NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),Part_no))),N'''') IS NOT NULL;';
    EXEC sys.sp_executesql @sql;

    /* Customer code -> stock (production) part, per line. COUNT = distinct stock parts; never TOP 1. */
    UPDATE w
       SET CandidateCount=x.Cnt,
           StockPartNo=CASE WHEN x.Cnt=1 THEN x.StockPartNo END,
           CatalogNo=CASE WHEN x.Cnt=1 THEN x.CatalogNo END,
           ConvSeverity=x.Sev
    FROM #Work w
    CROSS APPLY
    (
        SELECT COUNT(*) AS Cnt, MIN(k.StockPartNo) AS StockPartNo, MIN(k.CatalogNo) AS CatalogNo,
               ISNULL(MAX(CASE k.QtyConversion WHEN 'UNKNOWN' THEN 2 WHEN 'REQUIRED' THEN 1 ELSE 0 END),0) AS Sev
        FROM MES.fn_FVN_StockPartCandidates(@SiteCode,@CustomerNo,w.CustomerPartNo) k
    ) x;

    /* Explicit PART -> FG rule is declared on the stock part. */
    UPDATE w SET DestinationSlotId=r.DestinationSlotId
    FROM #Work w
    JOIN MES.FVN_CustomerOrderPartSupplyRule r
      ON r.SiteCode=@SiteCode AND r.CustomerNo=@CustomerNo AND r.PartNo=w.StockPartNo
     AND r.SourceAreaCode='PART' AND r.IsActive=1
     AND r.EffectiveFrom<=@Today AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=@Today)
    WHERE w.CandidateCount=1;

    UPDATE #Work
       SET ResultCode=CASE
               WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN 'INVALID_ROW'
               WHEN CandidateCount=0 THEN 'CODE_NOT_FOUND'
               WHEN CandidateCount>1 THEN 'MULTIPLE_STOCK_PART'
               WHEN ConvSeverity>0 THEN 'QTY_CONVERSION'
               WHEN DestinationSlotId IS NULL THEN 'NO_RULE'
               ELSE 'ELIGIBLE' END,
           [Message]=CASE
               WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN N'Thiếu số đơn hoặc Slgiao không hợp lệ.'
               WHEN CandidateCount=0 THEN N'Không tìm thấy mã sản xuất cho mã khách; kiểm tra đồng bộ IFS / Cross Reference.'
               WHEN CandidateCount>1 THEN N'Mã khách ứng với nhiều mã sản xuất; cần chọn thủ công.'
               WHEN ConvSeverity>0 THEN N'Cần quy tắc quy đổi số lượng trước khi tạo yêu cầu.'
               WHEN DestinationSlotId IS NULL THEN N'Chưa thuộc luồng 20-PART / chưa khai kho FG đích cho mã sản xuất này.'
               ELSE NULL END;

    BEGIN TRY
        BEGIN TRANSACTION;

        /* Plan: compare eligible lines with the existing request (locked), decide CREATED/UPDATED/... */
        UPDATE w
           SET ResultCode=CASE
                   WHEN q.RequestId IS NULL THEN 'CREATED'
                   WHEN q.Status='CANCELLED' THEN 'CANCELLED_EXISTS'
                   WHEN q.RequestedQty=w.Qty AND q.PartNo=w.StockPartNo AND q.DestinationSlotId=w.DestinationSlotId
                        AND q.OrderNo=w.OrderNo THEN 'UNCHANGED'
                   WHEN q.Status='REQUESTED' THEN 'UPDATED'
                   ELSE 'CHANGE_BLOCKED' END,
               [Message]=CASE
                   WHEN q.RequestId IS NULL THEN N'Đã tạo yêu cầu xuất từ 20-PART.'
                   WHEN q.Status='CANCELLED' THEN N'Yêu cầu của dòng này đã bị hủy; không tự tạo lại.'
                   WHEN q.RequestedQty=w.Qty AND q.PartNo=w.StockPartNo AND q.DestinationSlotId=w.DestinationSlotId
                        AND q.OrderNo=w.OrderNo THEN N'Không thay đổi.'
                   WHEN q.Status='REQUESTED' THEN N'Đã cập nhật yêu cầu chưa xuất theo đơn mới.'
                   ELSE N'Yêu cầu đã xuất một phần/đủ; thay đổi bị chặn, cần xử lý thủ công.' END
        FROM #Work w
        LEFT JOIN MES.FVN_CustomerOrderPartRequest q WITH(UPDLOCK,HOLDLOCK)
          ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE w.ResultCode='ELIGIBLE';

        UPDATE q
           SET RequestedQty=w.Qty,PartNo=w.StockPartNo,CustomerPartNo=w.CustomerPartNo,CatalogNo=w.CatalogNo,
               DestinationSlotId=w.DestinationSlotId,OrderNo=w.OrderNo,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM MES.FVN_CustomerOrderPartRequest q
        JOIN #Work w ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
                    AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE w.ResultCode='UPDATED' AND q.Status='REQUESTED';

        INSERT MES.FVN_CustomerOrderPartRequest
            (RequestNo,SiteCode,CustomerNo,SourceTableName,SourceRowId,OrderNo,PartNo,CustomerPartNo,CatalogNo,
             RequestedQty,DestinationSlotId,IdempotencyKey,CreatedBy)
        SELECT N'CORQ-'+CONVERT(nvarchar(12),NEXT VALUE FOR MES.FVN_CustomerOrderPartRequestNoSeq),
               @SiteCode,@CustomerNo,@OrderTableName,w.SourceRowId,w.OrderNo,w.StockPartNo,w.CustomerPartNo,w.CatalogNo,
               w.Qty,w.DestinationSlotId,
               CONVERT(nvarchar(64),HASHBYTES('SHA2_256',CONVERT(varbinary(max),
                   N'CUSTOMER_ORDER|'+@SiteCode+N'|'+@CustomerNo+N'|'+@OrderTableName+N'|'+CONVERT(nvarchar(30),w.SourceRowId))),2),
               @ActorCode
        FROM #Work w
        WHERE w.ResultCode='CREATED';

        /* Orphans: a request whose source line was deleted or delivered. REQUESTED -> cancelled; PARTIAL -> reported. */
        CREATE TABLE #Orphan
        (
            RequestId bigint NOT NULL PRIMARY KEY, SourceRowId bigint NOT NULL, OrderNo nvarchar(100) NULL,
            CustomerPartNo nvarchar(100) NULL, CatalogNo nvarchar(100) NULL, StockPartNo nvarchar(100) NULL,
            Qty decimal(19,6) NULL, RequestNo nvarchar(50) NOT NULL, Status varchar(20) NOT NULL
        );
        INSERT #Orphan(RequestId,SourceRowId,OrderNo,CustomerPartNo,CatalogNo,StockPartNo,Qty,RequestNo,Status)
        SELECT q.RequestId,q.SourceRowId,q.OrderNo,q.CustomerPartNo,q.CatalogNo,q.PartNo,q.RequestedQty,q.RequestNo,q.Status
        FROM MES.FVN_CustomerOrderPartRequest q WITH(UPDLOCK,HOLDLOCK)
        WHERE q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo AND q.SourceTableName=@OrderTableName
          AND q.Status IN('REQUESTED','PARTIAL')
          AND NOT EXISTS(SELECT 1 FROM #Work w WHERE w.SourceRowId=q.SourceRowId);

        UPDATE q SET Status='CANCELLED',ClosedAtUtc=SYSUTCDATETIME(),UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM MES.FVN_CustomerOrderPartRequest q
        JOIN #Orphan o ON o.RequestId=q.RequestId
        WHERE o.Status='REQUESTED';

        INSERT MES.FVN_CustomerOrderImportCheck
            (BatchId,SiteCode,CustomerNo,SourceTableName,SourceRowId,OrderNo,CustomerPartNo,CatalogNo,StockPartNo,
             Qty,ResultCode,[Message],RequestNo,CheckedBy)
        SELECT @BatchId,@SiteCode,@CustomerNo,@OrderTableName,w.SourceRowId,w.OrderNo,w.CustomerPartNo,w.CatalogNo,w.StockPartNo,
               w.Qty,w.ResultCode,w.[Message],q.RequestNo,@ActorCode
        FROM #Work w
        LEFT JOIN MES.FVN_CustomerOrderPartRequest q
          ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        UNION ALL
        SELECT @BatchId,@SiteCode,@CustomerNo,@OrderTableName,o.SourceRowId,o.OrderNo,o.CustomerPartNo,o.CatalogNo,o.StockPartNo,
               o.Qty,
               CASE o.Status WHEN 'REQUESTED' THEN 'CANCELLED_SOURCE_REMOVED' ELSE 'ORPHAN_BLOCKED' END,
               CASE o.Status WHEN 'REQUESTED' THEN N'Dòng đơn đã bị xóa/đã giao; yêu cầu chưa xuất đã được hủy.'
                             ELSE N'Dòng đơn đã bị xóa/đã giao nhưng yêu cầu đã xuất một phần; cần xử lý thủ công.' END,
               o.RequestNo,@ActorCode
        FROM #Orphan o;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT @BatchId AS BatchId,c.ResultCode,COUNT(*) AS [RowCount]
    FROM MES.FVN_CustomerOrderImportCheck c
    WHERE c.BatchId=@BatchId
    GROUP BY c.ResultCode
    ORDER BY c.ResultCode;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='262')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('262',N'Customer order PART import: stock-part resolution, no delivered lines, upsert, check history');
GO