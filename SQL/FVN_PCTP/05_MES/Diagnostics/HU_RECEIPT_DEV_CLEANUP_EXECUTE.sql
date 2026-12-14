/*
  DEVELOPMENT DATA CLEANUP: invalid VN2W Handling Units + Component Receipts.
  SQL Server 2016 compatible. Destructive when @Commit=1.
  Scope is intentionally pinned to the exact IDs observed in the read-only
  precheck dated 2026-12-14. It does not delete master data or valid receipts.

  IMPORTANT:
    1) Backup FVN_PCTP before execution.
    2) First run with @Commit=0 (default) and inspect every result set.
    3) Set @Commit=1 only after the dry-run reports READY.
    4) Inventory receipt postings are reversed through the canonical posting
       adapter; original inventory transactions remain in the immutable ledger.
    5) HU 1 is retained as sealed historical evidence: its append-only material
       event references ComponentIssueLine 1 and InventoryTransaction 34.
    6) The linked issue movement is reversed, but its issue line/header are
       retained; the issue header is marked CANCELLED.
    7) If any lot has other inventory movements, insufficient available stock,
       unexpected FK dependants, or changed candidate counts, the script aborts.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Commit bit = 0; -- CHANGE TO 1 ONLY TO COMMIT THE CLEANUP
DECLARE @ActorCode nvarchar(100) = N'DEV_DATA_CLEANUP_20261214';
DECLARE @ExpectedHU int = 15;
DECLARE @ExpectedReceiptLines int = 48;

-- Make reruns safe in the same SSMS session after an earlier error.
IF OBJECT_ID(N'tempdb..#IssueWork') IS NOT NULL DROP TABLE #IssueWork;
IF OBJECT_ID(N'tempdb..#POWork') IS NOT NULL DROP TABLE #POWork;
IF OBJECT_ID(N'tempdb..#ReceiptWork') IS NOT NULL DROP TABLE #ReceiptWork;
IF OBJECT_ID(N'tempdb..#TargetReceiptLine') IS NOT NULL DROP TABLE #TargetReceiptLine;
IF OBJECT_ID(N'tempdb..#TargetHU') IS NOT NULL DROP TABLE #TargetHU;
IF OBJECT_ID(N'tempdb..#UnknownHuFk') IS NOT NULL DROP TABLE #UnknownHuFk;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 61500, N'Chỉ được chạy trong database FVN_PCTP.', 1;
IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
    THROW 61501, N'Thiếu canonical inventory posting adapter dbo.usp_FVN_PCTP_PostStockMovement.', 1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
    THROW 61502, N'Thiếu bảng canonical cần thiết; không thể tiếp tục.', 1;

CREATE TABLE #TargetHU(HandlingUnitId bigint NOT NULL PRIMARY KEY);
INSERT #TargetHU(HandlingUnitId)
VALUES (2),(3),(4),(5),(6),(7),(8),(9),(10),(11),(12),(13),(14),(15),(17);

CREATE TABLE #TargetReceiptLine(ComponentReceiptLineId bigint NOT NULL PRIMARY KEY);
INSERT #TargetReceiptLine(ComponentReceiptLineId)
VALUES
 (1),(2),(3),(4),(5),(6),(7),(8),(9),(10),(11),(12),(13),(14),(15),(16),(17),
 (18),(19),(20),(21),(22),(23),(24),(25),(26),(27),(28),(29),(30),(31),(32),(33),(34),
 (38),(39),(40),(41),(42),(43),(44),(45),(46),
 (56),(57),(58),(59),(62);

CREATE TABLE #POWork
(
    PurchaseOrderId bigint NOT NULL PRIMARY KEY,
    OriginalStatus varchar(30) NOT NULL
);

CREATE TABLE #IssueWork
(
    ComponentIssueLineId bigint NOT NULL PRIMARY KEY,
    ComponentIssueId bigint NOT NULL,
    ComponentDemandLineId bigint NOT NULL,
    InventoryTransactionId bigint NOT NULL,
    Quantity decimal(19,6) NOT NULL,
    FromSlotId int NOT NULL,
    ToSlotId int NOT NULL,
    IssueNo nvarchar(80) NOT NULL,
    IdempotencyKey nvarchar(180) NOT NULL,
    ReversalTransactionId bigint NULL
);

CREATE TABLE #ReceiptWork
(
    ComponentReceiptLineId bigint NOT NULL PRIMARY KEY,
    SiteCode nvarchar(30) NOT NULL,
    PartNo nvarchar(100) NOT NULL,
    ComponentLotId bigint NOT NULL,
    MaterialLotId bigint NOT NULL,
    ReceivedQty decimal(19,6) NOT NULL,
    InventoryTransactionId bigint NOT NULL,
    ReferenceNo nvarchar(100) NULL,
    IdempotencyKey nvarchar(180) NULL,
    SlotId int NULL,
    ReversalTransactionId bigint NULL
);

BEGIN TRY
    BEGIN TRANSACTION;

    /* Exact-set guard: no broad lifecycle/status predicate is used to select deletes. */
    IF (SELECT COUNT(*) FROM #TargetHU) <> @ExpectedHU
       OR (SELECT COUNT(*) FROM #TargetReceiptLine) <> @ExpectedReceiptLines
        THROW 61503, N'Danh sách ID nội bộ không đúng số lượng mong đợi.', 1;

    IF (SELECT COUNT(*)
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitLifecycle l WITH(UPDLOCK,HOLDLOCK)
          ON l.HandlingUnitId=h.HandlingUnitId
        JOIN #TargetHU t ON t.HandlingUnitId=h.HandlingUnitId
        WHERE h.SiteCode=N'VN2W' AND l.LifecycleState='LEGACY_UNCLASSIFIED') <> @ExpectedHU
        THROW 61504, N'Tập 15 HU rác không còn khớp chính xác với precheck (Site VN2W / LEGACY_UNCLASSIFIED); HU1 được giữ làm lịch sử.', 1;

    IF EXISTS
    (
        SELECT 1
        FROM #TargetHU t
        LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=t.HandlingUnitId
        WHERE h.HandlingUnitId IS NULL
    )
        THROW 61505, N'Thiếu một hoặc nhiều HU mục tiêu.', 1;

    IF (SELECT COUNT(*)
        FROM MES.FVN_ComponentReceiptLine r WITH(UPDLOCK,HOLDLOCK)
        JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId
        JOIN MES.FVN_InventoryTransaction it ON it.InventoryTransactionId=r.InventoryTransactionId
        WHERE r.SiteCode=N'VN2W'
          AND r.ReceivedHandlingUnitId IS NULL
          AND r.ReceivedLabelPrintId IS NULL
          AND it.MovementType='RECEIPT'
          AND it.ReferenceType='COMPONENT_PO_RECEIPT'
          AND it.ReversalOfTransactionId IS NULL
          AND it.ToLocationNo=N'A0-PART'
          AND it.ToStockState='AVAILABLE'
          AND it.Quantity=r.ReceivedQty
          AND it.SiteCode=r.SiteCode
          AND it.PartNo=r.PartNo
          AND it.MaterialLotId=r.MaterialLotId) <> @ExpectedReceiptLines
        THROW 61506, N'48 receipt line/transaction không còn khớp đầy đủ điều kiện precheck.', 1;

    /* Protect the two valid HU-linked receipts and all allocation audit rows. */
    IF EXISTS
    (
        SELECT 1 FROM MES.FVN_ComponentReceiptLine r
        JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId
        WHERE r.ReceivedHandlingUnitId IS NOT NULL OR r.ReceivedLabelPrintId IS NOT NULL
    )
        THROW 61507, N'Có receipt mục tiêu đã được gắn HU/LabelPrint; dừng để bảo vệ dữ liệu hợp lệ.', 1;

    IF EXISTS
    (
        SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=a.ComponentReceiptLineId
    )
        THROW 61508, N'Có allocation audit thuộc receipt mục tiêu; không tự động xóa audit.', 1;

    IF EXISTS
    (
        SELECT 1 FROM MES.FVN_ComponentReceiptLine r
        JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId
        WHERE r.SiteCode<>N'VN2W'
    )
        THROW 61509, N'Phát hiện receipt ngoài VN2W trong danh sách mục tiêu.', 1;

    INSERT #ReceiptWork
        (ComponentReceiptLineId,SiteCode,PartNo,ComponentLotId,MaterialLotId,ReceivedQty,
         InventoryTransactionId,ReferenceNo,IdempotencyKey)
    SELECT r.ComponentReceiptLineId,r.SiteCode,r.PartNo,r.ComponentLotId,r.MaterialLotId,r.ReceivedQty,
           r.InventoryTransactionId,it.ReferenceNo,it.IdempotencyKey
    FROM MES.FVN_ComponentReceiptLine r
    JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId
    JOIN MES.FVN_InventoryTransaction it ON it.InventoryTransactionId=r.InventoryTransactionId;

    /* Snapshot original PO workflow state before recomputing receipt-derived status. */
    INSERT #POWork(PurchaseOrderId,OriginalStatus)
    SELECT DISTINCT poh.PurchaseOrderId,CONVERT(varchar(30),poh.Status)
    FROM MES.FVN_ComponentPurchaseOrder poh
    JOIN MES.FVN_ComponentPurchaseOrderLine pol ON pol.PurchaseOrderId=poh.PurchaseOrderId
    JOIN MES.FVN_ComponentLot c ON c.PurchaseOrderLineId=pol.PurchaseOrderLineId
    JOIN #ReceiptWork w ON w.ComponentLotId=c.ComponentLotId;

    /*
      The only permitted non-receipt movements are posted component issues
      whose business lines point to those exact transactions. Their stock
      movement is reversed WIP -> PART before reversing the receipts.
    */
    INSERT #IssueWork
        (ComponentIssueLineId,ComponentIssueId,ComponentDemandLineId,InventoryTransactionId,
         Quantity,FromSlotId,ToSlotId,IssueNo,IdempotencyKey)
    SELECT DISTINCT il.ComponentIssueLineId,il.ComponentIssueId,il.ComponentDemandLineId,
           il.InventoryTransactionId,il.Quantity,il.FromSlotId,il.ToSlotId,
           i.IssueNo,il.IdempotencyKey
    FROM MES.FVN_ComponentIssueLine il
    JOIN MES.FVN_ComponentIssue i ON i.ComponentIssueId=il.ComponentIssueId
    JOIN MES.FVN_InventoryTransaction x ON x.InventoryTransactionId=il.InventoryTransactionId
    JOIN #ReceiptWork w ON w.SiteCode=x.SiteCode AND w.PartNo=x.PartNo
                       AND w.MaterialLotId=x.MaterialLotId
    WHERE x.MovementType='MOVE'
      AND x.ReferenceType='COMPONENT_TO_WIP'
      AND i.Status='POSTED'
      AND x.Quantity=il.Quantity
      AND x.FromLocationNo=N'A0-PART'
      AND x.ToLocationNo=N'A0-WIP'
      AND x.FromStockState='AVAILABLE'
      AND x.ToStockState='WIP'
      AND x.ReversalOfTransactionId IS NULL;

    IF EXISTS
    (
        SELECT 1
        FROM #ReceiptWork w
        JOIN MES.FVN_InventoryTransaction x
          ON x.SiteCode=w.SiteCode AND x.PartNo=w.PartNo AND x.MaterialLotId=w.MaterialLotId
        LEFT JOIN #ReceiptWork rw ON rw.InventoryTransactionId=x.InventoryTransactionId
        LEFT JOIN #IssueWork iw ON iw.InventoryTransactionId=x.InventoryTransactionId
        WHERE rw.InventoryTransactionId IS NULL AND iw.InventoryTransactionId IS NULL
    )
        THROW 61510, N'LOT mục tiêu có giao dịch ngoài receipt/component issue đã xác minh; dừng để bảo vệ tồn kho.', 1;

    IF EXISTS
    (
        SELECT 1 FROM #IssueWork iw
        JOIN MES.FVN_InventoryTransaction x ON x.InventoryTransactionId=iw.InventoryTransactionId
        WHERE x.SiteCode<>N'VN2W'
           OR x.ReferenceNo<>iw.IssueNo
           OR x.ReferenceLineNo<>iw.ComponentDemandLineId
    )
        THROW 61522, N'Component issue transaction không khớp chứng từ; dừng.', 1;



    /* The 48 posted receipt rows must be uniquely mapped to A0-PART slot. */
    UPDATE w
       SET SlotId=sml.SlotId
    FROM #ReceiptWork w
    JOIN dbo.FVN_SlotMesLocation sml
      ON sml.SiteCode=w.SiteCode
     AND sml.LocationNo=N'A0-PART'
     AND sml.IsPrimary=1 AND sml.IsActive=1;

    IF EXISTS(SELECT 1 FROM #ReceiptWork WHERE SlotId IS NULL)
        THROW 61511, N'Không tìm thấy SlotId primary/active cho A0-PART; không thể gọi adapter đảo kho.', 1;

    IF EXISTS
    (
        SELECT SiteCode,PartNo,MaterialLotId
        FROM #ReceiptWork
        GROUP BY SiteCode,PartNo,MaterialLotId
        HAVING COUNT(DISTINCT SlotId)<>1
    )
        THROW 61512, N'Mapping A0-PART không nhất quán theo LOT.', 1;

    /* Known HU child rows from the successful precheck. Refuse unknown direct FK dependants. */
    IF EXISTS
    (
        SELECT 1
        FROM MES.FVN_HandlingUnitContent c JOIN #TargetHU t ON t.HandlingUnitId=c.HandlingUnitId
    ) AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent c JOIN #TargetHU t ON t.HandlingUnitId=c.HandlingUnitId)<>15
        THROW 61513, N'Số HU content rows của 15 HU mục tiêu đã thay đổi; dừng.', 1;
    IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitLifecycle l JOIN #TargetHU t ON t.HandlingUnitId=l.HandlingUnitId)<>15
        THROW 61514, N'Số HU lifecycle rows của 15 HU mục tiêu đã thay đổi; dừng.', 1;
    IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitLifecycleEvent e JOIN #TargetHU t ON t.HandlingUnitId=e.HandlingUnitId)<>15
        THROW 61515, N'Số HU lifecycle event rows của 15 HU mục tiêu đã thay đổi; dừng.', 1;
    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e JOIN #TargetHU t ON t.HandlingUnitId=e.HandlingUnitId)
        THROW 61516, N'15 HU cần xóa có material event append-only; dừng để bảo vệ lịch sử.', 1;

    /* Refuse unreviewed FK children of target HU/receipt rows (excluding known child tables). */
    CREATE TABLE #UnknownHuFk(ForeignKeyName sysname NOT NULL,ChildTable nvarchar(300) NOT NULL,ChildRows bigint NOT NULL);
    DECLARE @FkNo int=1,@FkMax int,@FkName sysname,@ChildSchema sysname,@ChildTable sysname,
            @ChildColumn sysname,@FkCount int,@FkSql nvarchar(max),@ChildFullName nvarchar(300);
    CREATE TABLE #HuFkMeta
    (
        RowNo int IDENTITY(1,1) PRIMARY KEY,
        ForeignKeyName sysname NOT NULL,ChildSchema sysname NOT NULL,
        ChildTable sysname NOT NULL,ChildColumn sysname NOT NULL,ColumnCount int NOT NULL
    );
    INSERT #HuFkMeta(ForeignKeyName,ChildSchema,ChildTable,ChildColumn,ColumnCount)
    SELECT fk.name,OBJECT_SCHEMA_NAME(fk.parent_object_id),OBJECT_NAME(fk.parent_object_id),
           pc.name,(SELECT COUNT(*) FROM sys.foreign_key_columns z WHERE z.constraint_object_id=fk.object_id)
    FROM sys.foreign_keys fk
    JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id=fk.object_id
    JOIN sys.columns rc ON rc.object_id=fk.referenced_object_id AND rc.column_id=fkc.referenced_column_id
    JOIN sys.columns pc ON pc.object_id=fk.parent_object_id AND pc.column_id=fkc.parent_column_id
    WHERE fk.referenced_object_id=OBJECT_ID(N'MES.FVN_HandlingUnit')
      AND rc.name=N'HandlingUnitId'
      AND NOT (OBJECT_SCHEMA_NAME(fk.parent_object_id)=N'MES'
               AND OBJECT_NAME(fk.parent_object_id) IN
               (N'FVN_HandlingUnitContent',N'FVN_HandlingUnitLifecycle',
                N'FVN_HandlingUnitLifecycleEvent',N'FVN_HandlingUnitMaterialEvent',
                N'FVN_HandlingUnitLabelPrint'));
    SELECT @FkMax=COUNT(*) FROM #HuFkMeta;
    WHILE @FkNo<=ISNULL(@FkMax,0)
    BEGIN
        SELECT @FkName=ForeignKeyName,@ChildSchema=ChildSchema,@ChildTable=ChildTable,
               @ChildColumn=ChildColumn,@FkCount=ColumnCount
        FROM #HuFkMeta WHERE RowNo=@FkNo;
        IF @FkCount<>1
            INSERT #UnknownHuFk VALUES(@FkName,QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable),-1);
        ELSE
        BEGIN
            SET @FkSql=N'INSERT #UnknownHuFk(ForeignKeyName,ChildTable,ChildRows)
                         SELECT @n,@t,COUNT_BIG(*) FROM '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N' c
                         JOIN #TargetHU h ON c.'+QUOTENAME(@ChildColumn)+N'=h.HandlingUnitId
                         HAVING COUNT_BIG(*)>0;';
            SET @ChildFullName=QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable);
            EXEC sys.sp_executesql @FkSql,N'@n sysname,@t nvarchar(300)',
                 @n=@FkName,@t=@ChildFullName;
        END;
        SET @FkNo=@FkNo+1;
    END;
    IF EXISTS(SELECT 1 FROM #UnknownHuFk)
    BEGIN
        SELECT * FROM #UnknownHuFk;
        THROW 61517, N'Có FK child HU ngoài danh sách cleanup đã rà soát; dừng để tránh orphan.', 1;
    END;
    DROP TABLE #HuFkMeta;
    DROP TABLE #UnknownHuFk;

    SELECT N'PREVIEW' AS Section,
           (SELECT COUNT(*) FROM #TargetHU) AS HUToDelete,
           (SELECT COUNT(*) FROM #TargetReceiptLine) AS ReceiptLinesToDelete,
           (SELECT COUNT(*) FROM #ReceiptWork) AS ReceiptMovementsToReverse,
           (SELECT COUNT(*) FROM #IssueWork) AS ComponentIssueMovementsToReverse,
           (SELECT COUNT(*) FROM MES.FVN_HandlingUnitLabelPrint p JOIN #TargetHU h ON p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId) AS HULabelPrintRows,
           @Commit AS CommitRequested;

    SELECT N'RECEIPT_REVERSAL_PREVIEW' AS Section,
           w.ComponentReceiptLineId,w.InventoryTransactionId,w.SiteCode,w.PartNo,
           w.MaterialLotId,w.ReceivedQty,w.ReferenceNo,w.SlotId
    FROM #ReceiptWork w
    ORDER BY w.ComponentReceiptLineId;

    IF @Commit=0
    BEGIN
        ROLLBACK TRANSACTION;
        SELECT N'DRY_RUN_OK_NO_DATA_CHANGED' AS Result,
               N'Không có dữ liệu nào bị thay đổi. Đổi @Commit=1 sau khi kiểm tra preview.' AS Detail;
        RETURN;
    END;

    /* Reverse the linked component issue first: WIP slot -> PART slot. */
    DECLARE @IssueLineId bigint,@IssueId bigint,@DemandLineId bigint,@IssueTxnId bigint,
            @IssueQty decimal(19,6),@IssueFromSlot int,@IssueToSlot int,@IssueNo nvarchar(80),
            @IssueKey nvarchar(180),@IssueReverseId bigint,@IssuePartNo nvarchar(100),
            @IssueMaterialLotId bigint,@IssueReverseKey nvarchar(180),@IssueRefLine int,
            @CleanupTransactionAtUtc datetime2(7);
    DECLARE issue_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT ComponentIssueLineId,ComponentIssueId,ComponentDemandLineId,InventoryTransactionId,
               Quantity,FromSlotId,ToSlotId,IssueNo,IdempotencyKey
        FROM #IssueWork ORDER BY ComponentIssueLineId;
    OPEN issue_cursor;
    FETCH NEXT FROM issue_cursor INTO @IssueLineId,@IssueId,@DemandLineId,@IssueTxnId,
        @IssueQty,@IssueFromSlot,@IssueToSlot,@IssueNo,@IssueKey;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @IssueReverseId=NULL;
        SET @CleanupTransactionAtUtc=SYSUTCDATETIME();
        SELECT @IssuePartNo=PartNo,@IssueMaterialLotId=MaterialLotId
        FROM MES.FVN_InventoryTransaction WHERE InventoryTransactionId=@IssueTxnId;
        SET @IssueReverseKey=N'DEV-CLEANUP-ISSUE-'+CONVERT(nvarchar(20),@IssueLineId);
        SET @IssueRefLine=CONVERT(int,@IssueLineId);
        EXEC dbo.usp_FVN_PCTP_PostStockMovement
            @SiteCode=N'VN2W',@PartNo=@IssuePartNo,@MaterialLotId=@IssueMaterialLotId,
            @MovementType='MOVE',@Quantity=@IssueQty,
            @ReferenceType='DEV_CLEANUP_REVERSAL',
            @IdempotencyKey=@IssueReverseKey,
            @ActorCode=@ActorCode,@InventoryTransactionId=@IssueReverseId OUTPUT,
            @FromSlotId=@IssueToSlot,@ToSlotId=@IssueFromSlot,
            @FromStockState='WIP',@ToStockState='AVAILABLE',
            @ReferenceNo=N'DEV-CLEANUP-20261214',
            @ReferenceLineNo=@IssueRefLine,
            @TransactionAtUtc=@CleanupTransactionAtUtc;
        IF @IssueReverseId IS NULL
            THROW 61524, N'Không tạo được giao dịch đảo component issue.', 1;
        UPDATE #IssueWork SET ReversalTransactionId=@IssueReverseId
        WHERE ComponentIssueLineId=@IssueLineId;
        FETCH NEXT FROM issue_cursor INTO @IssueLineId,@IssueId,@DemandLineId,@IssueTxnId,
            @IssueQty,@IssueFromSlot,@IssueToSlot,@IssueNo,@IssueKey;
    END;
    CLOSE issue_cursor;
    DEALLOCATE issue_cursor;

    /* Reverse each exact receipt through the canonical posting adapter.
       The adapter enforces available balance and creates immutable ledger rows. */
    DECLARE @LineId bigint,@Site nvarchar(30),@Part nvarchar(100),@LotId bigint,
            @Qty decimal(19,6),@SlotId int,@ReverseTxnId bigint,@ReverseKey nvarchar(180),@RefLineNo int;
    DECLARE receipt_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT ComponentReceiptLineId,SiteCode,PartNo,MaterialLotId,ReceivedQty,SlotId
        FROM #ReceiptWork ORDER BY ComponentReceiptLineId;
    OPEN receipt_cursor;
    FETCH NEXT FROM receipt_cursor INTO @LineId,@Site,@Part,@LotId,@Qty,@SlotId;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @ReverseTxnId=NULL;
        SET @CleanupTransactionAtUtc=SYSUTCDATETIME();
        SET @RefLineNo=CONVERT(int,@LineId);
        SET @ReverseKey=CONCAT(N'DEV-CLEANUP-RECEIPT-',CONVERT(nvarchar(20),@LineId));
        EXEC dbo.usp_FVN_PCTP_PostStockMovement
            @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@LotId,
            @MovementType='ISSUE',@Quantity=@Qty,
            @ReferenceType='DEV_CLEANUP_REVERSAL',
            @IdempotencyKey=@ReverseKey,@ActorCode=@ActorCode,
            @InventoryTransactionId=@ReverseTxnId OUTPUT,
            @FromSlotId=@SlotId,@ToSlotId=NULL,
            @FromStockState='AVAILABLE',@ToStockState=NULL,
            @ReferenceNo=N'DEV-CLEANUP-20261214',
            @ReferenceLineNo=@RefLineNo,
            @TransactionAtUtc=@CleanupTransactionAtUtc;
        IF @ReverseTxnId IS NULL
            THROW 61518, N'Adapter không trả InventoryTransactionId cho giao dịch đảo.', 1;
        UPDATE #ReceiptWork
           SET ReversalTransactionId=@ReverseTxnId
        WHERE ComponentReceiptLineId=@LineId;
        FETCH NEXT FROM receipt_cursor INTO @LineId,@Site,@Part,@LotId,@Qty,@SlotId;
    END;
    CLOSE receipt_cursor;
    DEALLOCATE receipt_cursor;

    /* Remove invalid receipt business lines only; original + reversal ledger rows remain. */
    DELETE r
    FROM MES.FVN_ComponentReceiptLine r
    JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId;
    IF @@ROWCOUNT<>@ExpectedReceiptLines
        THROW 61519, N'Không xóa đủ 48 receipt lines; rollback toàn bộ.', 1;

    /* Recompute derived receipt counters from surviving receipt lines. */
    UPDATE c
       SET ReceivedQty=ISNULL(x.ReceivedQty,0),
           Status=CASE WHEN ISNULL(x.ReceivedQty,0)<=0 THEN 'ISSUED'
                       WHEN ISNULL(x.ReceivedQty,0)>=c.IssuedQty THEN 'RECEIVED'
                       ELSE 'PARTIALLY_RECEIVED' END
    FROM MES.FVN_ComponentLot c
    JOIN (SELECT DISTINCT ComponentLotId FROM #ReceiptWork) affected
      ON affected.ComponentLotId=c.ComponentLotId
    OUTER APPLY
    (
        SELECT SUM(r2.ReceivedQty) AS ReceivedQty
        FROM MES.FVN_ComponentReceiptLine r2
        WHERE r2.ComponentLotId=c.ComponentLotId
          AND r2.InventoryTransactionId IS NOT NULL
    ) x;

    /* Recompute PO-line received counters and header status from surviving ComponentLot facts. */
    UPDATE pol
       SET ReceivedQty=ISNULL(x.ReceivedQty,0)
    FROM MES.FVN_ComponentPurchaseOrderLine pol
    JOIN (SELECT DISTINCT c.PurchaseOrderLineId
          FROM MES.FVN_ComponentLot c
          JOIN #ReceiptWork w ON w.ComponentLotId=c.ComponentLotId) affected
      ON affected.PurchaseOrderLineId=pol.PurchaseOrderLineId
    OUTER APPLY
    (
        SELECT SUM(c2.ReceivedQty) AS ReceivedQty
        FROM MES.FVN_ComponentLot c2
        WHERE c2.PurchaseOrderLineId=pol.PurchaseOrderLineId
    ) x;

    UPDATE poh
       SET Status=CASE
           WHEN poh.Status IN ('CANCELLED','CLOSED') THEN poh.Status
           WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
                           WHERE x.PurchaseOrderId=poh.PurchaseOrderId AND x.ReceivedQty<x.OrderQty)
             THEN 'RECEIVED'
           WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine x
                       WHERE x.PurchaseOrderId=poh.PurchaseOrderId AND x.ReceivedQty>0)
             THEN 'PARTIALLY_RECEIVED'
           WHEN pw.OriginalStatus IN ('RECEIVED','PARTIALLY_RECEIVED')
             THEN 'RELEASED'
           ELSE pw.OriginalStatus END,
           UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
    FROM MES.FVN_ComponentPurchaseOrder poh
    JOIN #POWork pw ON pw.PurchaseOrderId=poh.PurchaseOrderId;

    /* Remove 15 invalid HU rows only. HU1 and all its history remain untouched. */
    DELETE p
    FROM MES.FVN_HandlingUnitLabelPrint p
    JOIN #TargetHU t ON p.LabelSubjectType='HU' AND p.LabelSubjectId=t.HandlingUnitId;

    DELETE e
    FROM MES.FVN_HandlingUnitLifecycleEvent e
    JOIN #TargetHU t ON t.HandlingUnitId=e.HandlingUnitId;

    DELETE l
    FROM MES.FVN_HandlingUnitLifecycle l
    JOIN #TargetHU t ON t.HandlingUnitId=l.HandlingUnitId;

    DELETE c
    FROM MES.FVN_HandlingUnitContent c
    JOIN #TargetHU t ON t.HandlingUnitId=c.HandlingUnitId;

    /* Mark the reversed issue cancelled, but retain its line as HU1's immutable-event FK target. */
    UPDATE dl
       SET IssuedQty=CASE WHEN dl.IssuedQty>=x.Qty THEN dl.IssuedQty-x.Qty ELSE 0 END
    FROM MES.FVN_ComponentDemandLine dl
    JOIN
    (
        SELECT ComponentDemandLineId,SUM(Quantity) AS Qty
        FROM #IssueWork GROUP BY ComponentDemandLineId
    ) x ON x.ComponentDemandLineId=dl.ComponentDemandLineId;

    UPDATE i
       SET Status='CANCELLED'
    FROM MES.FVN_ComponentIssue i
    WHERE EXISTS(SELECT 1 FROM #IssueWork iw WHERE iw.ComponentIssueId=i.ComponentIssueId);

    UPDATE dh
       SET Status=CASE
          WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine dl
                          WHERE dl.ComponentDemandId=dh.ComponentDemandId AND dl.IssuedQty<dl.NetRequiredQty)
            THEN 'FULFILLED'
          WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine dl
                      WHERE dl.ComponentDemandId=dh.ComponentDemandId AND dl.IssuedQty>0)
            THEN 'PARTIAL'
          ELSE 'OPEN' END
    FROM MES.FVN_ComponentDemandHeader dh
    WHERE EXISTS(SELECT 1 FROM #IssueWork iw
                 JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=iw.ComponentDemandLineId
                 WHERE dl.ComponentDemandId=dh.ComponentDemandId);

    DELETE h
    FROM MES.FVN_HandlingUnit h
    JOIN #TargetHU t ON t.HandlingUnitId=h.HandlingUnitId;
    IF @@ROWCOUNT<>@ExpectedHU
        THROW 61520, N'Không xóa đủ 16 HU; rollback toàn bộ.', 1;

    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine r JOIN #TargetReceiptLine t ON t.ComponentReceiptLineId=r.ComponentReceiptLineId)
       OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h JOIN #TargetHU t ON t.HandlingUnitId=h.HandlingUnitId)
        THROW 61521, N'Postcheck còn sót receipt/HU mục tiêu.', 1;

    COMMIT TRANSACTION;

    SELECT N'CLEANUP_COMMITTED' AS Result,
           @ExpectedHU AS DeletedHandlingUnits,
           CAST(1 AS int) AS RetainedHistoricalHandlingUnitId1,
           @ExpectedReceiptLines AS DeletedReceiptLines,
           (SELECT COUNT(*) FROM #IssueWork WHERE ReversalTransactionId IS NOT NULL) AS ReversedComponentIssueMovements,
           (SELECT COUNT(*) FROM #ReceiptWork WHERE ReversalTransactionId IS NOT NULL) AS ReversedReceiptMovements,
           N'Original inventory ledger retained; reversal ledger posted through canonical adapter.' AS InventoryLedgerPolicy;
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local','issue_cursor')>=0 CLOSE issue_cursor;
    IF CURSOR_STATUS('local','issue_cursor')>-3 DEALLOCATE issue_cursor;
    IF CURSOR_STATUS('local','receipt_cursor')>=0 CLOSE receipt_cursor;
    IF CURSOR_STATUS('local','receipt_cursor')>-3 DEALLOCATE receipt_cursor;
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

DROP TABLE #IssueWork;
DROP TABLE #ReceiptWork;
DROP TABLE #TargetReceiptLine;
DROP TABLE #TargetHU;
