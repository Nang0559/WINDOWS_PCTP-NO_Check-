/*
 Migration 156: delivery scanner consumes the sealed container QR and reserves its exact canonical LOT.
 Prerequisites: 139 (session FIFO reserve), 154 (business LOT code), 155 (handling unit).
 This replaces FIFO-only behavior for FVN-HU QR; legacy QR payloads retain FIFO compatibility.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55650,N'Migration 156 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='139')
    THROW 55651,N'Apply migration 139 first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='154')
    THROW 55652,N'Apply corrected migration 154 first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='155')
    THROW 55653,N'Apply migration 155 first.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P') IS NULL
    THROW 55654,N'Delivery scan/allocation objects are required.',1;
GO
IF COL_LENGTH(N'MES.FVN_DeliveryScan',N'HandlingUnitId') IS NULL
    ALTER TABLE MES.FVN_DeliveryScan ADD HandlingUnitId bigint NULL;
IF COL_LENGTH(N'MES.FVN_DeliveryScan',N'ProductionLotCode') IS NULL
    ALTER TABLE MES.FVN_DeliveryScan ADD ProductionLotCode nvarchar(120) NULL;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitDeliveryClaim',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HandlingUnitDeliveryClaim
    (
        HandlingUnitId bigint NOT NULL,
        DeliverySessionId uniqueidentifier NOT NULL,
        DeliveryScanId bigint NOT NULL,
        ClaimStatus varchar(16) NOT NULL,
        ClaimedBy nvarchar(128) NOT NULL,
        ClaimedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUClaim_ClaimedAt DEFAULT SYSUTCDATETIME(),
        ShippedAtUtc datetime2(3) NULL,
        CONSTRAINT PK_FVN_HandlingUnitDeliveryClaim PRIMARY KEY(HandlingUnitId),
        CONSTRAINT UQ_FVN_HUClaim_Scan UNIQUE(DeliveryScanId),
        CONSTRAINT FK_FVN_HUClaim_HandlingUnit FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HUClaim_Session FOREIGN KEY(DeliverySessionId) REFERENCES MES.FVN_DeliverySession(DeliverySessionId),
        CONSTRAINT FK_FVN_HUClaim_Scan FOREIGN KEY(DeliveryScanId) REFERENCES MES.FVN_DeliveryScan(DeliveryScanId),
        CONSTRAINT CK_FVN_HUClaim_Status CHECK(ClaimStatus IN('RESERVED','SHIPPED','RELEASED'))
    );
END;
GO
IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HandlingUnitShip',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HandlingUnitShip;
GO
CREATE TRIGGER MES.tr_FVN_DeliveryAllocation_HandlingUnitShip ON MES.FVN_DeliveryAllocation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH PostedHandlingUnits AS
    (
        SELECT DISTINCT s.HandlingUnitId
        FROM inserted i
        JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=i.DeliveryScanId
        WHERE i.AllocationStatus='POSTED' AND s.HandlingUnitId IS NOT NULL
    )
    UPDATE h SET HandlingUnitStatus='SHIPPED',ShippedAtUtc=SYSUTCDATETIME()
    FROM MES.FVN_HandlingUnit h
    JOIN PostedHandlingUnits p ON p.HandlingUnitId=h.HandlingUnitId
    WHERE h.HandlingUnitStatus='SEALED';

    UPDATE c SET ClaimStatus='SHIPPED',ShippedAtUtc=SYSUTCDATETIME()
    FROM MES.FVN_HandlingUnitDeliveryClaim c
    JOIN inserted i ON i.DeliveryScanId=c.DeliveryScanId
    WHERE i.AllocationStatus='POSTED' AND c.ClaimStatus='RESERVED';
END;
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
            @RowsPicked int=0,@ContainerUid uniqueidentifier=NULL,@HandlingUnitId bigint=NULL,
            @ContainerMaterialLotId bigint=NULL,@ContainerSite nvarchar(30),@ContainerPartNo nvarchar(100),
            @ContainerPackedQty decimal(19,6),@ContainerStatus varchar(16),@ContainerBusinessCode nvarchar(120),
            @IsHandlingUnitQr bit=0;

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

        /* A sealed handling-unit QR is an exact LOT/package identity, not a generic FIFO token. */
        IF LEFT(@QrPayload,7)=N'FVN-HU:'
        BEGIN
            SET @IsHandlingUnitQr=1;
            SET @ContainerUid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));
            IF @ContainerUid IS NULL
                THROW 58340,N'Handling unit QR format is invalid.',1;
            SELECT @HandlingUnitId=h.HandlingUnitId,@ContainerSite=h.SiteCode,
                   @ContainerStatus=h.HandlingUnitStatus,@ContainerMaterialLotId=c.MaterialLotId,
                   @ContainerPartNo=c.PartNo,@ContainerPackedQty=c.PackedQty,
                   @ContainerBusinessCode=c.ProductionLotCode
            FROM MES.FVN_HandlingUnit h
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
            WHERE h.HandlingUnitUid=@ContainerUid AND h.QrPayload=@QrPayload;
            IF @HandlingUnitId IS NULL
                THROW 58341,N'Handling unit QR is not registered.',1;
            IF @ContainerSite<>@SiteCode
                THROW 58342,N'Handling unit belongs to another Site.',1;
            IF @ContainerStatus<>'SEALED'
                THROW 58343,N'Only a SEALED handling unit can be scanned for delivery.',1;
            IF @ScanQty<>@ContainerPackedQty
                THROW 58344,N'Scan quantity must equal the sealed container label quantity.',1;
        END;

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
        IF @HandlingUnitId IS NOT NULL AND @ContainerPartNo<>@PartNo
            THROW 58345,N'Handling unit PartNo does not match the selected delivery order line.',1;
        IF @HandlingUnitId IS NOT NULL AND EXISTS
            (SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim WITH(UPDLOCK,HOLDLOCK)
             WHERE HandlingUnitId=@HandlingUnitId AND ClaimStatus<>'RELEASED')
            THROW 58346,N'This handling unit has already been claimed by another delivery scan/session.',1;

        SET @Remaining=@LineRequired-@LineAllocated-@LineShipped;
        IF @Remaining<=0 OR @ScanQty>@Remaining
            THROW 58324,N'Scan quantity exceeds the unallocated order-line quantity.',1;

        INSERT MES.FVN_DeliveryScan
            (DeliverySessionId,DeliverySessionLineId,QrHash,QrPayload,FactoryPartNo,ScanQty,ScanStatus,
             ScannerStationCode,ScannedBy,HandlingUnitId,ProductionLotCode)
        VALUES
            (@DeliverySessionId,@DeliverySessionLineId,@QrHash,@QrPayload,@PartNo,@ScanQty,'RECEIVED',
             NULLIF(@ScannerStationCode,N''),@ScannedBy,@HandlingUnitId,@ContainerBusinessCode);
        SET @DeliveryScanId=SCOPE_IDENTITY();
        IF @HandlingUnitId IS NOT NULL
        BEGIN
            IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim WITH(UPDLOCK,HOLDLOCK)
                      WHERE HandlingUnitId=@HandlingUnitId AND ClaimStatus='RELEASED')
                UPDATE MES.FVN_HandlingUnitDeliveryClaim
                   SET DeliverySessionId=@DeliverySessionId,DeliveryScanId=@DeliveryScanId,
                       ClaimStatus='RESERVED',ClaimedBy=@ScannedBy,ClaimedAtUtc=SYSUTCDATETIME(),ShippedAtUtc=NULL
                WHERE HandlingUnitId=@HandlingUnitId AND ClaimStatus='RELEASED';
            ELSE
                INSERT MES.FVN_HandlingUnitDeliveryClaim(HandlingUnitId,DeliverySessionId,DeliveryScanId,ClaimStatus,ClaimedBy)
                VALUES(@HandlingUnitId,@DeliverySessionId,@DeliveryScanId,'RESERVED',@ScannedBy);
        END;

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
              AND (@ContainerMaterialLotId IS NULL OR b.MaterialLotId=@ContainerMaterialLotId)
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
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim
    @HandlingUnitId bigint,@Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
    IF @HandlingUnitId IS NULL OR @Actor IS NULL THROW 55655,N'HandlingUnitId and Actor are required.',1;
    BEGIN TRY
        BEGIN TRAN;
        DECLARE @SessionId uniqueidentifier,@ScanId bigint,@Qty decimal(19,6),@SessionStatus varchar(20);
        SELECT @SessionId=DeliverySessionId,@ScanId=DeliveryScanId
        FROM MES.FVN_HandlingUnitDeliveryClaim WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HandlingUnitId AND ClaimStatus='RESERVED';
        IF @SessionId IS NULL THROW 55656,N'No active RESERVED delivery claim exists for this container.',1;
        SELECT @SessionStatus=SessionStatus FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@SessionId;
        IF @SessionStatus NOT IN('OPEN','PREPARING')
            THROW 55657,N'Cannot release a container from a confirmed/closed delivery session.',1;
        SELECT @Qty=ScanQty FROM MES.FVN_DeliveryScan WHERE DeliveryScanId=@ScanId;
        IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation WHERE DeliveryScanId=@ScanId AND AllocationStatus='POSTED')
            THROW 55658,N'Posted container allocation cannot be released.',1;

        ;WITH QtyByBalance AS
        (
            SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliveryScanId=@ScanId AND AllocationStatus='ALLOCATED'
            GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState
        )
        UPDATE b SET ReservedQty=CASE WHEN b.ReservedQty>=q.Qty THEN b.ReservedQty-q.Qty ELSE 0 END,
                      UpdatedAtUtc=SYSUTCDATETIME()
        FROM MES.FVN_InventoryBalance b
        JOIN QtyByBalance q ON q.SiteCode=b.SiteCode AND q.PartNo=b.PartNo
          AND q.MaterialLotId=b.MaterialLotId AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;

        UPDATE MES.FVN_DeliveryAllocation SET AllocationStatus='CANCELLED'
        WHERE DeliveryScanId=@ScanId AND AllocationStatus='ALLOCATED';

        UPDATE l SET AllocatedQty=CASE WHEN l.AllocatedQty>=@Qty THEN l.AllocatedQty-@Qty ELSE 0 END,
            LineStatus=CASE WHEN l.AllocatedQty-@Qty+l.ShippedQty>=l.RequiredQty THEN 'ALLOCATED'
                           WHEN l.AllocatedQty-@Qty>0 THEN 'PARTIAL' ELSE 'OPEN' END
        FROM MES.FVN_DeliverySessionLine l
        JOIN MES.FVN_DeliveryScan s ON s.DeliverySessionLineId=l.DeliverySessionLineId
          AND s.DeliverySessionId=l.DeliverySessionId
        WHERE s.DeliveryScanId=@ScanId;

        UPDATE MES.FVN_DeliveryScan SET ScanStatus='REJECTED',ValidationCode='HU_RELEASED',
            ValidationMessage=N'Handling Unit claim released by '+@Actor
        WHERE DeliveryScanId=@ScanId;
        UPDATE MES.FVN_HandlingUnitDeliveryClaim SET ClaimStatus='RELEASED'
        WHERE HandlingUnitId=@HandlingUnitId AND ClaimStatus='RESERVED';
        COMMIT;
        SELECT @HandlingUnitId HandlingUnitId,'RELEASED' ClaimStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='156')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('156',N'Delivery scans resolve sealed handling unit QR to exact LOT and claim container');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='156';
GO
