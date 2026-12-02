/*
 Migration 141: confirm delivery by DeliverySessionId.
 Requires 140. Converts allocations from RESERVED to POSTED, releases their ReservedQty
 and posts canonical ISSUE through the location-native PCTP adapter in one transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58430,N'Migration 141 may run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='140')
    THROW 58431,N'Migration 140 is required.',1;
IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') IS NULL
    THROW 58432,N'Location posting adapter and delivery preflight are required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    RETURN;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_Confirm AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_Confirm
    @DeliverySessionId uniqueidentifier,
    @ConfirmedBy nvarchar(128)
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
            @EmitDetails=0;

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

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('141',N'Delivery session confirmation posts canonical ISSUE and records transaction IDs');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141';
GO
