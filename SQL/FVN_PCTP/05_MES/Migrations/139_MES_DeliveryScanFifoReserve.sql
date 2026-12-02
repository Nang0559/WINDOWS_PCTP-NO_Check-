/*
 Migration 139: register delivery QR and reserve canonical FIFO LOT/location quantity.
 Requires 135 (canonical balances), 136 (FIFO policy), 137 (session read model),
          138 (delivery scan/allocation tables), 129 (MaterialLotId).
 This step records a scan and reserves inventory; it does NOT issue/decrement on-hand.
 Confirmation must consume these reservations and post ISSUE through migration 025
 within one transaction. Legacy TMP/DOCQR sources are not read here.
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58310,N'Migration 139 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58311,N'MES.FVN_SchemaMigration is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='129')
    THROW 58312,N'Migration 129 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    THROW 58313,N'Migration 135 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='136')
    THROW 58314,N'Migration 136 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='137')
    THROW 58315,N'Migration 137 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='138')
    THROW 58316,N'Migration 138 is required.',1;
IF OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_MaterialLot_Ensure',N'P') IS NULL
    THROW 58317,N'Canonical balance, LOT FIFO view or MaterialLot resolver is missing.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='139')
    RETURN;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate
    @DeliverySessionId uniqueidentifier,
    @DeliverySessionLineId bigint,
    @QrPayload nvarchar(1000),
    @ScanQty decimal(19,6),
    @ScannedBy nvarchar(128),
    @ScannerStationCode nvarchar(100)=NULL,
    @DeliveryScanId bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @DeliverySessionId IS NULL OR @DeliverySessionLineId IS NULL
       OR NULLIF(LTRIM(RTRIM(@QrPayload)),N'') IS NULL
       OR @ScanQty IS NULL OR @ScanQty<=0 OR NULLIF(LTRIM(RTRIM(@ScannedBy)),N'') IS NULL
        THROW 58320,N'Session, order line, QR payload, positive quantity and user are required.',1;

    DECLARE @QrHash binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),@QrPayload));
    DECLARE @SiteCode nvarchar(30),@PartNo nvarchar(100),@LineRequired decimal(19,6),
            @LineAllocated decimal(19,6),@LineShipped decimal(19,6),
            @SessionStatus varchar(20),@ExistingScanId bigint,@ExistingLineId bigint,
            @ExistingQty decimal(19,6),@Remaining decimal(19,6),@Need decimal(19,6),@Pick decimal(19,6),
            @LotId bigint,@LocationNo nvarchar(100),@StockState varchar(16),
            @Available decimal(19,6),@FifoAtUtc datetime2(3),@LotNo nvarchar(120),
            @RowsPicked int=0;

    BEGIN TRY
        BEGIN TRANSACTION;

        /* Serialize scans within this delivery session; same QR retry returns prior result. */
        SELECT @SiteCode=SiteCode,@SessionStatus=SessionStatus
        FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId;

        IF @SiteCode IS NULL
            THROW 58321,N'Delivery session was not found.',1;
        IF @SessionStatus NOT IN('OPEN','PREPARING')
            THROW 58322,N'Delivery session is not open for scanning.',1;

        SELECT @ExistingScanId=DeliveryScanId,@ExistingQty=ScanQty
        FROM MES.FVN_DeliveryScan WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId AND QrHash=@QrHash;
        IF @ExistingScanId IS NOT NULL
        BEGIN
            SELECT @ExistingLineId=DeliverySessionLineId
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND DeliveryScanId=@ExistingScanId;
            IF ISNULL(@ExistingLineId,-1)<>@DeliverySessionLineId OR ISNULL(@ExistingQty,-1)<>@ScanQty
                THROW 58326,N'This QR was already processed with a different order line or quantity.',1;
        END;

        IF @ExistingScanId IS NOT NULL
        BEGIN
            SELECT @DeliveryScanId=@ExistingScanId;
            COMMIT TRANSACTION;
            SELECT s.DeliveryScanId,s.ScanStatus,s.ScanQty,
                   a.DeliveryAllocationId,a.MaterialLotId,a.LocationNo,a.StockState,a.AllocatedQty
            FROM MES.FVN_DeliveryScan s
            LEFT JOIN MES.FVN_DeliveryAllocation a
              ON a.DeliverySessionId=s.DeliverySessionId AND a.DeliveryScanId=s.DeliveryScanId
            WHERE s.DeliveryScanId=@ExistingScanId
            ORDER BY a.DeliveryAllocationId;
            RETURN;
        END;

        SELECT @PartNo=NULLIF(LTRIM(RTRIM(FactoryPartNo)),N''),
               @LineRequired=RequiredQty,@LineAllocated=AllocatedQty,@LineShipped=ShippedQty
        FROM MES.FVN_DeliverySessionLine WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId
          AND DeliverySessionLineId=@DeliverySessionLineId
          AND LineStatus IN('OPEN','ALLOCATED','PARTIAL');

        IF @PartNo IS NULL
            THROW 58323,N'Order line not found, not active, or FactoryPartNo is not resolved.',1;

        SET @Remaining=@LineRequired-@LineAllocated-@LineShipped;
        IF @Remaining<=0 OR @ScanQty>@Remaining
            THROW 58324,N'Scan quantity exceeds the unallocated order-line quantity.',1;

        INSERT MES.FVN_DeliveryScan
            (DeliverySessionId,DeliverySessionLineId,QrHash,QrPayload,FactoryPartNo,ScanQty,ScanStatus,
             ScannerStationCode,ScannedBy)
        VALUES
            (@DeliverySessionId,@DeliverySessionLineId,@QrHash,@QrPayload,@PartNo,@ScanQty,'RECEIVED',
             NULLIF(@ScannerStationCode,N''),@ScannedBy);
        SET @DeliveryScanId=SCOPE_IDENTITY();

        SET @Need=@ScanQty;
        /*
          Cursor is FIFO by canonical lot timestamp, then LOT and location.
          UPDLOCK/HOLDLOCK keeps each balance row protected until this transaction ends.
          ReserveQty is increased, not OnHandQty; available balance is recalculated at each row.
        */
        DECLARE FifoCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT b.MaterialLotId,b.LocationNo,b.StockState,
                   l.FifoAtUtc,l.LotNo
            FROM MES.FVN_InventoryBalance b WITH(UPDLOCK,HOLDLOCK)
            INNER JOIN MES.vw_FVN_InventoryLotBalance l
              ON l.SiteCode=b.SiteCode AND l.PartNo=b.PartNo AND l.MaterialLotId=b.MaterialLotId
            INNER JOIN MES.FVN_IfsInventoryLocation loc
              ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo AND loc.IsActive=1
            WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo
              AND b.StockState IN('AVAILABLE','FG')
              AND b.OnHandQty>b.ReservedQty
            ORDER BY l.FifoAtUtc,l.LotNo,b.LocationNo,b.StockState,b.MaterialLotId;

        OPEN FifoCursor;
        FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@FifoAtUtc,@LotNo;

        WHILE @@FETCH_STATUS=0 AND @Need>0
        BEGIN
            SET @Available=0;
            SELECT @Available=OnHandQty-ReservedQty
            FROM MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
            WHERE SiteCode=@SiteCode AND PartNo=@PartNo
              AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState;

            IF @Available>0
            BEGIN
                SET @Pick=CASE WHEN @Available>=@Need THEN @Need ELSE @Available END;
                UPDATE MES.FVN_InventoryBalance
                   SET ReservedQty=ReservedQty+@Pick,UpdatedAtUtc=SYSUTCDATETIME()
                WHERE SiteCode=@SiteCode AND PartNo=@PartNo
                  AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState
                  AND OnHandQty-ReservedQty>=@Pick;

                IF @@ROWCOUNT=1
                BEGIN
                    INSERT MES.FVN_DeliveryAllocation
                        (DeliverySessionId,DeliverySessionLineId,DeliveryScanId,SiteCode,PartNo,
                         MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)
                    VALUES
                        (@DeliverySessionId,@DeliverySessionLineId,@DeliveryScanId,@SiteCode,@PartNo,
                         @LotId,@LocationNo,@StockState,@Pick,'ALLOCATED',@ScannedBy);
                    SET @Need=@Need-@Pick;
                    SET @RowsPicked=@RowsPicked+1;
                END;
            END;
            FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@FifoAtUtc,@LotNo;
        END;

        CLOSE FifoCursor;
        DEALLOCATE FifoCursor;

        IF @Need>0
            THROW 58325,N'Canonical inventory is insufficient for the requested scan quantity; reservation rolled back.',1;

        UPDATE MES.FVN_DeliveryScan
           SET ScanStatus='ALLOCATED',ValidationCode='OK',ValidationMessage=NULL
        WHERE DeliveryScanId=@DeliveryScanId;

        UPDATE MES.FVN_DeliverySessionLine
           SET AllocatedQty=AllocatedQty+@ScanQty,
               LineStatus=CASE WHEN AllocatedQty+@ScanQty>=RequiredQty THEN 'ALLOCATED' ELSE 'PARTIAL' END
        WHERE DeliverySessionId=@DeliverySessionId
          AND DeliverySessionLineId=@DeliverySessionLineId;

        UPDATE MES.FVN_DeliverySession
           SET SessionStatus='PREPARING'
        WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='OPEN';

        COMMIT TRANSACTION;

        SELECT @DeliveryScanId AS DeliveryScanId,'ALLOCATED' AS ScanStatus,
               @ScanQty AS ScanQty,@RowsPicked AS AllocationCount;
        SELECT DeliveryAllocationId,MaterialLotId,LocationNo,StockState,AllocatedQty
        FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND DeliveryScanId=@DeliveryScanId
        ORDER BY DeliveryAllocationId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','FifoCursor')>=0 CLOSE FifoCursor;
        IF CURSOR_STATUS('local','FifoCursor')>-3 DEALLOCATE FifoCursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('139',N'Delivery QR scan idempotency and FIFO quantity reservation');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='139';
GO
