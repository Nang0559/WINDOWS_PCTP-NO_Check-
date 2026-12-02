/*
 Migration 161: delivery session lifecycle hardening.
 Requires 141 (confirm) and 156 (handling-unit claim).

 1. MES.usp_FVN_Delivery_CancelSession   - cancel an OPEN/PREPARING session and release every
    ALLOCATED reservation (ReservedQty), scan, line and handling-unit claim atomically.
    Before this migration only Confirm (141) and the handling-unit release (156) could reduce
    ReservedQty, so an abandoned session kept stock reserved forever.
 2. MES.usp_FVN_Delivery_ReleaseStaleSessions - releases idle sessions that still hold reservations.
    It is never scheduled by this migration; run it explicitly or from a SQL Agent job.
 3. MES.FVN_DeliveryScanRejection + MES.usp_FVN_Delivery_LogRejectedScan - append-only audit of
    rejected scans. ScanAndAllocate rolls the scan row back on failure, so the rejection is
    logged separately and never occupies the (DeliverySessionId,QrHash) idempotency key.
 4. Preflight gains LINE_OVER_REQUIRED, ONHAND_SHORT and the optional strict @AllowPartial=0
    (LINE_SHORT). Confirm gains @AllowPartial. Both default to 1, i.e. behaviour of 140/141.

 Guard: SET NOEXEC ON skips every later batch when this migration is already applied or a
 prerequisite is missing, so a plain SSMS/sqlcmd run can never half-apply it.
 SQL Server 2016: no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    RAISERROR(N'Migration 161 may run only in FVN_PCTP.',16,1);
    SET NOEXEC ON;
END
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
BEGIN
    RAISERROR(N'Migration 141 is required.',16,1);
    SET NOEXEC ON;
END
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='156')
BEGIN
    RAISERROR(N'Migration 156 is required.',16,1);
    SET NOEXEC ON;
END
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitDeliveryClaim',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
BEGIN
    RAISERROR(N'Delivery confirm/preflight procedures or handling-unit claim table are missing.',16,1);
    SET NOEXEC ON;
END
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='161')
BEGIN
    PRINT N'Migration 161 is already applied; skipping.';
    SET NOEXEC ON;
END
GO

IF COL_LENGTH(N'MES.FVN_DeliverySession',N'CancelReason') IS NULL
    ALTER TABLE MES.FVN_DeliverySession ADD CancelReason nvarchar(400) NULL;
GO

IF OBJECT_ID(N'MES.FVN_DeliveryScanRejection',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DeliveryScanRejection
    (
        DeliveryScanRejectionId bigint IDENTITY(1,1) NOT NULL,
        DeliverySessionId uniqueidentifier NOT NULL,
        DeliverySessionLineId bigint NULL,
        QrHash binary(32) NOT NULL,
        QrPayload nvarchar(1000) NULL,
        ScanQty decimal(19,6) NULL,
        ErrorNumber int NULL,
        ErrorMessage nvarchar(500) NOT NULL,
        ScannerStationCode nvarchar(100) NULL,
        ScannedBy nvarchar(128) NOT NULL,
        RejectedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_DeliveryScanRejection_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_DeliveryScanRejection PRIMARY KEY(DeliveryScanRejectionId),
        CONSTRAINT FK_FVN_DeliveryScanRejection_Session FOREIGN KEY(DeliverySessionId)
            REFERENCES MES.FVN_DeliverySession(DeliverySessionId)
    );
    CREATE INDEX IX_FVN_DeliveryScanRejection_Session
        ON MES.FVN_DeliveryScanRejection(DeliverySessionId,RejectedAtUtc);
END
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_CancelSession AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_CancelSession
    @DeliverySessionId uniqueidentifier,
    @CancelledBy nvarchar(128),
    @Reason nvarchar(400)=NULL,
    @EmitResult bit=1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@CancelledBy)),N'') IS NULL
        THROW 58450,N'DeliverySessionId and canceller are required.',1;

    DECLARE @Status varchar(20),@ReleasedAllocations int=0,@RejectedScans int=0,
            @Note nvarchar(500)=LEFT(N'Session cancelled by '+LTRIM(RTRIM(@CancelledBy))
                                     +ISNULL(N': '+NULLIF(LTRIM(RTRIM(@Reason)),N''),N''),500);

    BEGIN TRY
        BEGIN TRANSACTION;

        /* Same lock order as ScanAndAllocate (139/156) and Confirm (141): session row first. */
        SELECT @Status=SessionStatus
        FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId;

        IF @Status IS NULL
            THROW 58451,N'Delivery session was not found.',1;

        IF @Status='CANCELLED'
        BEGIN
            COMMIT TRANSACTION;
            IF @EmitResult=1
                SELECT @DeliverySessionId AS DeliverySessionId,'CANCELLED' AS SessionStatus,
                       0 AS ReleasedAllocationCount,0 AS RejectedScanCount;
            RETURN;
        END;

        IF @Status NOT IN('OPEN','PREPARING')
            THROW 58452,N'Only an OPEN or PREPARING delivery session can be cancelled.',1;

        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation
                  WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED')
            THROW 58453,N'Session has posted ISSUE allocations; use a controlled return/reversal instead.',1;

        SELECT @ReleasedAllocations=COUNT(*)
        FROM MES.FVN_DeliveryAllocation WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED';

        ;WITH QtyByBalance AS
        (
            SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) AS Qty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState
        )
        UPDATE b
           SET ReservedQty=CASE WHEN b.ReservedQty>=q.Qty THEN b.ReservedQty-q.Qty ELSE 0 END,
               UpdatedAtUtc=SYSUTCDATETIME()
        FROM MES.FVN_InventoryBalance b
        INNER JOIN QtyByBalance q
          ON q.SiteCode=b.SiteCode AND q.PartNo=b.PartNo AND q.MaterialLotId=b.MaterialLotId
         AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;

        UPDATE MES.FVN_DeliveryAllocation
           SET AllocationStatus='CANCELLED'
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED';

        UPDATE MES.FVN_DeliveryScan
           SET ScanStatus='REJECTED',ValidationCode='SESSION_CANCELLED',ValidationMessage=@Note
        WHERE DeliverySessionId=@DeliverySessionId
          AND ScanStatus IN('RECEIVED','ACCEPTED','ALLOCATED');
        SET @RejectedScans=@@ROWCOUNT;

        UPDATE MES.FVN_HandlingUnitDeliveryClaim
           SET ClaimStatus='RELEASED'
        WHERE DeliverySessionId=@DeliverySessionId AND ClaimStatus='RESERVED';

        UPDATE MES.FVN_DeliverySessionLine
           SET AllocatedQty=0,LineStatus='CANCELLED'
        WHERE DeliverySessionId=@DeliverySessionId AND ShippedQty=0;

        UPDATE MES.FVN_DeliverySession
           SET SessionStatus='CANCELLED',ClosedBy=@CancelledBy,ClosedAtUtc=SYSUTCDATETIME(),
               CancelReason=NULLIF(LTRIM(RTRIM(@Reason)),N'')
        WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus IN('OPEN','PREPARING');

        IF @@ROWCOUNT<>1
            THROW 58454,N'Delivery session state changed before cancellation.',1;

        COMMIT TRANSACTION;

        IF @EmitResult=1
            SELECT @DeliverySessionId AS DeliverySessionId,'CANCELLED' AS SessionStatus,
                   @ReleasedAllocations AS ReleasedAllocationCount,@RejectedScans AS RejectedScanCount;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_ReleaseStaleSessions',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ReleaseStaleSessions AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_ReleaseStaleSessions
    @IdleHours int,
    @Actor nvarchar(128),
    @MaxSessions int=50,
    @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @IdleHours IS NULL OR @IdleHours<1
        THROW 58460,N'@IdleHours must be at least 1.',1;
    IF @MaxSessions IS NULL OR @MaxSessions<1 OR @MaxSessions>500
        THROW 58461,N'@MaxSessions must be between 1 and 500.',1;
    IF NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 58462,N'@Actor is required.',1;

    DECLARE @Cutoff datetime2(3)=DATEADD(HOUR,-@IdleHours,SYSUTCDATETIME()),
            @Id uniqueidentifier,
            @Reason nvarchar(400)=N'Auto-released: no activity for '+CONVERT(nvarchar(12),@IdleHours)+N' hour(s).';
    DECLARE @Pending TABLE(DeliverySessionId uniqueidentifier NOT NULL PRIMARY KEY);
    CREATE TABLE #Result(DeliverySessionId uniqueidentifier NOT NULL,Outcome varchar(12) NOT NULL,Detail nvarchar(500) NULL);

    /* Only sessions that actually hold a reservation and have had no scan/allocation since the cutoff. */
    INSERT @Pending(DeliverySessionId)
    SELECT TOP(@MaxSessions) s.DeliverySessionId
    FROM MES.FVN_DeliverySession s
    WHERE s.SessionStatus IN('OPEN','PREPARING')
      AND s.CreatedAtUtc<@Cutoff
      AND (@SiteCode IS NULL OR s.SiteCode=@SiteCode)
      AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                 WHERE a.DeliverySessionId=s.DeliverySessionId AND a.AllocationStatus='ALLOCATED')
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan x
                     WHERE x.DeliverySessionId=s.DeliverySessionId AND x.ScannedAtUtc>=@Cutoff)
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a2
                     WHERE a2.DeliverySessionId=s.DeliverySessionId AND a2.CreatedAtUtc>=@Cutoff)
    ORDER BY s.CreatedAtUtc;

    WHILE EXISTS(SELECT 1 FROM @Pending)
    BEGIN
        SELECT TOP(1) @Id=DeliverySessionId FROM @Pending ORDER BY DeliverySessionId;
        DELETE @Pending WHERE DeliverySessionId=@Id;
        BEGIN TRY
            EXEC MES.usp_FVN_Delivery_CancelSession
                @DeliverySessionId=@Id,@CancelledBy=@Actor,@Reason=@Reason,@EmitResult=0;
            INSERT #Result VALUES(@Id,'CANCELLED',NULL);
        END TRY
        BEGIN CATCH
            INSERT #Result VALUES(@Id,'FAILED',LEFT(ERROR_MESSAGE(),500));
        END CATCH;
    END;

    SELECT DeliverySessionId,Outcome,Detail FROM #Result ORDER BY Outcome,DeliverySessionId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_LogRejectedScan',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_LogRejectedScan AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_LogRejectedScan
    @DeliverySessionId uniqueidentifier,
    @DeliverySessionLineId bigint=NULL,
    @QrPayload nvarchar(1000),
    @ScanQty decimal(19,6)=NULL,
    @ScannedBy nvarchar(128),
    @ScannerStationCode nvarchar(100)=NULL,
    @ErrorNumber int=NULL,
    @ErrorMessage nvarchar(500)
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@QrPayload)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@ScannedBy)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ErrorMessage)),N'') IS NULL
        THROW 58470,N'Session, QR payload, user and error message are required.',1;

    INSERT MES.FVN_DeliveryScanRejection
        (DeliverySessionId,DeliverySessionLineId,QrHash,QrPayload,ScanQty,ErrorNumber,ErrorMessage,
         ScannerStationCode,ScannedBy)
    SELECT s.DeliverySessionId,@DeliverySessionLineId,
           HASHBYTES('SHA2_256',CONVERT(varbinary(max),@QrPayload)),@QrPayload,@ScanQty,@ErrorNumber,
           LEFT(@ErrorMessage,500),NULLIF(@ScannerStationCode,N''),@ScannedBy
    FROM MES.FVN_DeliverySession s
    WHERE s.DeliverySessionId=@DeliverySessionId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_Preflight AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_Preflight
    @DeliverySessionId uniqueidentifier,
    @CanConfirm bit OUTPUT,
    @EmitDetails bit=1,
    @AllowPartial bit=1
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliverySessionId IS NULL
        THROW 58420,N'DeliverySessionId is required.',1;

    DECLARE @Status varchar(20);
    SELECT @Status=SessionStatus FROM MES.FVN_DeliverySession
    WHERE DeliverySessionId=@DeliverySessionId;

    CREATE TABLE #Issues
    (
        CheckCode varchar(40) NOT NULL,
        DeliverySessionLineId bigint NULL,
        Message nvarchar(400) NOT NULL
    );

    IF @Status IS NULL
        INSERT #Issues VALUES('SESSION_NOT_FOUND',NULL,N'Không tìm thấy phiên giao hàng.');
    ELSE IF @Status NOT IN('PREPARING')
        INSERT #Issues VALUES('SESSION_NOT_PREPARING',NULL,N'Phiên phải ở trạng thái PREPARING mới được xác nhận.');

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation
                  WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED')
        INSERT #Issues VALUES('NO_ALLOCATION',NULL,N'Phiên chưa có phân bổ tồn kho.');

    IF EXISTS
    (
        SELECT 1 FROM MES.FVN_DeliveryScan
        WHERE DeliverySessionId=@DeliverySessionId AND ScanStatus NOT IN('ALLOCATED','POSTED')
    )
        INSERT #Issues VALUES('SCAN_NOT_ALLOCATED',NULL,N'Có QR chưa được phân bổ thành công.');

    INSERT #Issues(CheckCode,DeliverySessionLineId,Message)
    SELECT 'LINE_ALLOCATION_MISMATCH',l.DeliverySessionLineId,
           N'Số lượng phân bổ trên dòng đơn không khớp chi tiết allocation.'
    FROM MES.FVN_DeliverySessionLine l
    OUTER APPLY
    (
        SELECT SUM(a.AllocatedQty) AS Qty
        FROM MES.FVN_DeliveryAllocation a
        WHERE a.DeliverySessionId=l.DeliverySessionId
          AND a.DeliverySessionLineId=l.DeliverySessionLineId
          AND a.AllocationStatus='ALLOCATED'
    ) x
    WHERE l.DeliverySessionId=@DeliverySessionId
      AND ABS(l.AllocatedQty-ISNULL(x.Qty,0))>0.000001;

    INSERT #Issues(CheckCode,DeliverySessionLineId,Message)
    SELECT 'RESERVATION_SHORT',NULL,
           N'Phân bổ vượt số lượng ReservedQty đang giữ tại LOT/vị trí.'
    WHERE EXISTS
    (
        SELECT 1
        FROM
        (
            SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState
        ) a
        LEFT JOIN MES.FVN_InventoryBalance b
          ON b.SiteCode=a.SiteCode AND b.PartNo=a.PartNo AND b.MaterialLotId=a.MaterialLotId
         AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState
        WHERE b.MaterialLotId IS NULL OR b.ReservedQty<a.Qty
    );

    /* 161: a line can never be allocated beyond its ordered quantity. */
    INSERT #Issues(CheckCode,DeliverySessionLineId,Message)
    SELECT 'LINE_OVER_REQUIRED',l.DeliverySessionLineId,
           N'Số lượng phân bổ cộng số đã giao vượt số lượng đặt hàng của dòng.'
    FROM MES.FVN_DeliverySessionLine l
    WHERE l.DeliverySessionId=@DeliverySessionId
      AND l.LineStatus<>'CANCELLED'
      AND l.AllocatedQty+l.ShippedQty>l.RequiredQty+0.000001;

    /* 161: optional strict mode. Default @AllowPartial=1 keeps the 140/141 behaviour. */
    IF ISNULL(@AllowPartial,1)=0
        INSERT #Issues(CheckCode,DeliverySessionLineId,Message)
        SELECT 'LINE_SHORT',l.DeliverySessionLineId,
               N'Dòng đơn chưa được phân bổ đủ số lượng đặt hàng.'
        FROM MES.FVN_DeliverySessionLine l
        WHERE l.DeliverySessionId=@DeliverySessionId
          AND l.LineStatus<>'CANCELLED'
          AND l.RequiredQty-l.AllocatedQty-l.ShippedQty>0.000001;

    /* 161: revalidate physical on-hand before the ISSUE, not only the reservation. */
    INSERT #Issues(CheckCode,DeliverySessionLineId,Message)
    SELECT 'ONHAND_SHORT',NULL,
           N'Tồn thực tế (OnHand) tại LOT/vị trí nhỏ hơn số lượng đã phân bổ.'
    WHERE EXISTS
    (
        SELECT 1
        FROM
        (
            SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState
        ) a
        LEFT JOIN MES.FVN_InventoryBalance b
          ON b.SiteCode=a.SiteCode AND b.PartNo=a.PartNo AND b.MaterialLotId=a.MaterialLotId
         AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState
        WHERE b.MaterialLotId IS NULL OR b.OnHandQty<a.Qty
    );

    SET @CanConfirm=CONVERT(bit,CASE WHEN EXISTS(SELECT 1 FROM #Issues) THEN 0 ELSE 1 END);
    IF @EmitDetails=1
    BEGIN
        SELECT @DeliverySessionId AS DeliverySessionId,
               @CanConfirm AS CanConfirm,
               (SELECT COUNT(*) FROM #Issues) AS IssueCount;
        SELECT CheckCode,DeliverySessionLineId,Message FROM #Issues ORDER BY CheckCode,DeliverySessionLineId;
    END;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_Confirm AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_Confirm
    @DeliverySessionId uniqueidentifier,
    @ConfirmedBy nvarchar(128),
    @AllowPartial bit=1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@ConfirmedBy)),N'') IS NULL
        THROW 58440,N'DeliverySessionId and confirmer are required.',1;

    DECLARE @Status varchar(20),@CanConfirm bit,
            @AllocationId bigint,@LineId bigint,@SiteCode nvarchar(30),
            @PartNo nvarchar(100),@LotId bigint,@LocationNo nvarchar(100),
            @StockState varchar(16),@Qty decimal(19,6),@TxnId bigint,
            @SessionReference nvarchar(100)=CONVERT(nvarchar(36),@DeliverySessionId),
            @IdempotencyKey nvarchar(180),@RowsPosted int=0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @Status=SessionStatus
        FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId;

        IF @Status IS NULL
            THROW 58441,N'Delivery session was not found.',1;

        IF @Status='CONFIRMED'
        BEGIN
            COMMIT TRANSACTION;
            SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
                   COUNT(*) AS PostedAllocationCount
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED';
            SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
                   AllocatedQty,InventoryTransactionId,PostedAtUtc
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            ORDER BY DeliveryAllocationId;
            RETURN;
        END;

        EXEC MES.usp_FVN_Delivery_Preflight
            @DeliverySessionId=@DeliverySessionId,
            @CanConfirm=@CanConfirm OUTPUT,
            @EmitDetails=0,
            @AllowPartial=@AllowPartial;

        IF ISNULL(@CanConfirm,0)=0
            THROW 58442,N'Delivery preflight failed. Read preflight issues before confirming.',1;

        DECLARE AllocationCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DeliveryAllocationId,DeliverySessionLineId,SiteCode,PartNo,
                   MaterialLotId,LocationNo,StockState,AllocatedQty
            FROM MES.FVN_DeliveryAllocation WITH(UPDLOCK,HOLDLOCK)
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            ORDER BY DeliveryAllocationId;

        OPEN AllocationCursor;
        FETCH NEXT FROM AllocationCursor INTO
            @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;

        WHILE @@FETCH_STATUS=0
        BEGIN
            /* Release this session's reservation immediately before ISSUE; both remain atomic. */
            UPDATE MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
               SET ReservedQty=ReservedQty-@Qty,UpdatedAtUtc=SYSUTCDATETIME()
            WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId
              AND LocationNo=@LocationNo AND StockState=@StockState
              AND ReservedQty>=@Qty AND OnHandQty>=@Qty;

            IF @@ROWCOUNT<>1
                THROW 58443,N'Allocation reservation is missing or insufficient at confirmation.',1;

            SET @IdempotencyKey=N'DELIVERY:'+CONVERT(nvarchar(36),@DeliverySessionId)
                                +N':ALLOC:'+CONVERT(nvarchar(20),@AllocationId);
            SET @TxnId=NULL;

            EXEC dbo.usp_FVN_PCTP_PostStockMovementByLocation
                @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@LotId,
                @MovementType='ISSUE',@Quantity=@Qty,
                @ReferenceType='DELIVERY',@IdempotencyKey=@IdempotencyKey,
                @ActorCode=@ConfirmedBy,@InventoryTransactionId=@TxnId OUTPUT,
                @FromLocationNo=@LocationNo,@FromStockState=@StockState,
                @ReferenceNo=@SessionReference,@ReferenceLineNo=NULL;

            IF @TxnId IS NULL
                THROW 58444,N'Canonical ISSUE did not return InventoryTransactionId.',1;

            UPDATE MES.FVN_DeliveryAllocation
               SET AllocationStatus='POSTED',InventoryTransactionId=@TxnId,PostedAtUtc=SYSUTCDATETIME()
            WHERE DeliveryAllocationId=@AllocationId
              AND DeliverySessionId=@DeliverySessionId
              AND AllocationStatus='ALLOCATED';

            IF @@ROWCOUNT<>1
                THROW 58445,N'Allocation status changed during confirmation.',1;

            SET @RowsPosted=@RowsPosted+1;

            FETCH NEXT FROM AllocationCursor INTO
                @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;
        END;

        CLOSE AllocationCursor;
        DEALLOCATE AllocationCursor;

        UPDATE s
           SET ShippedQty=s.ShippedQty+x.PostedQty,
               LineStatus=CASE WHEN s.ShippedQty+x.PostedQty>=s.RequiredQty THEN 'SHIPPED' ELSE 'PARTIAL' END
        FROM MES.FVN_DeliverySessionLine s
        INNER JOIN
        (
            SELECT DeliverySessionLineId,SUM(AllocatedQty) AS PostedQty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            GROUP BY DeliverySessionLineId
        ) x ON x.DeliverySessionLineId=s.DeliverySessionLineId
        WHERE s.DeliverySessionId=@DeliverySessionId;

        UPDATE MES.FVN_DeliveryScan
           SET ScanStatus='POSTED'
        WHERE DeliverySessionId=@DeliverySessionId
          AND ScanStatus='ALLOCATED'
          AND NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_DeliveryAllocation a
              WHERE a.DeliverySessionId=@DeliverySessionId
                AND a.DeliveryScanId=MES.FVN_DeliveryScan.DeliveryScanId
                AND a.AllocationStatus<>'POSTED'
          );

        UPDATE MES.FVN_DeliverySession
           SET SessionStatus='CONFIRMED',ClosedBy=@ConfirmedBy,ClosedAtUtc=SYSUTCDATETIME()
        WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='PREPARING';

        IF @@ROWCOUNT<>1
            THROW 58446,N'Delivery session state changed before final confirmation.',1;

        COMMIT TRANSACTION;

        SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
               @RowsPosted AS PostedAllocationCount;
        SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
               AllocatedQty,InventoryTransactionId,PostedAtUtc
        FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
        ORDER BY DeliveryAllocationId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','AllocationCursor')>=0 CLOSE AllocationCursor;
        IF CURSOR_STATUS('local','AllocationCursor')>-3 DEALLOCATE AllocationCursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='161')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('161',N'Delivery session cancel/release, stale-session sweep, rejected-scan audit, stricter preflight');
GO
SET NOEXEC OFF;
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='161';
GO
