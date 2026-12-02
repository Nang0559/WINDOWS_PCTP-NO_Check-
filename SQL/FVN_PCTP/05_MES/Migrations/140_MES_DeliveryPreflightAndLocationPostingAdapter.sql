/*
 Migration 140: location-native posting adapter and delivery preflight.
 Requires 025 canonical posting adapter, 135 balance views and 139 session scan/FIFO reserve.
 Adds a location-based sibling to the existing slot-mapped 025 adapter so delivery confirmation
 does not require a physical SlotId.
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58400,N'Migration 140 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58401,N'MES.FVN_SchemaMigration is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
    THROW 58402,N'Migration 025 canonical posting adapter is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    THROW 58403,N'Migration 135 canonical inventory balance views are required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='139')
    THROW 58404,N'Migration 139 session FIFO reservation is required.',1;
IF OBJECT_ID(N'MES.usp_PostInventoryMovement',N'P') IS NULL
   OR OBJECT_ID(N'MES.FVN_IfsInventoryLocation',N'U') IS NULL
    THROW 58405,N'Canonical movement procedure or IFS location master is missing.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='140')
    RETURN;
GO

IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_PCTP_PostStockMovementByLocation AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_PCTP_PostStockMovementByLocation
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @MaterialLotId bigint,
    @MovementType varchar(20),
    @Quantity decimal(19,6),
    @ReferenceType varchar(30),
    @IdempotencyKey nvarchar(180),
    @ActorCode nvarchar(100),
    @InventoryTransactionId bigint OUTPUT,
    @FromLocationNo nvarchar(100)=NULL,
    @ToLocationNo nvarchar(100)=NULL,
    @FromStockState varchar(16)=NULL,
    @ToStockState varchar(16)=NULL,
    @ReferenceNo nvarchar(100)=NULL,
    @ReferenceLineNo int=NULL,
    @TransactionAtUtc datetime2(3)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @UomCode nvarchar(40);

    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 58410,N'PCTP site is not registered or inactive.',1;
    SELECT @UomCode=UnitMeas FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
    IF @UomCode IS NULL THROW 58411,N'PartNo does not exist in IFS for this SiteCode.',1;
    IF LEN(@UomCode)>30 THROW 58412,N'IFS UOM exceeds canonical posting width.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot
                  WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId)
        THROW 58413,N'MaterialLotId does not belong to SiteCode and PartNo.',1;

    IF @FromLocationNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM MES.FVN_IfsInventoryLocation
        WHERE SiteCode=@SiteCode AND LocationNo=@FromLocationNo AND IsActive=1)
        THROW 58414,N'Source location is not active in IFS for this Site.',1;
    IF @ToLocationNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM MES.FVN_IfsInventoryLocation
        WHERE SiteCode=@SiteCode AND LocationNo=@ToLocationNo AND IsActive=1)
        THROW 58415,N'Destination location is not active in IFS for this Site.',1;

    EXEC MES.usp_PostInventoryMovement
        @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@MaterialLotId,
        @MovementType=@MovementType,@Quantity=@Quantity,@UomCode=@UomCode,
        @ReferenceType=@ReferenceType,@IdempotencyKey=@IdempotencyKey,
        @TransactionAtUtc=@TransactionAtUtc,@ActorCode=@ActorCode,
        @InventoryTransactionId=@InventoryTransactionId OUTPUT,
        @FromLocationNo=@FromLocationNo,@ToLocationNo=@ToLocationNo,
        @FromStockState=@FromStockState,@ToStockState=@ToStockState,
        @ReferenceNo=@ReferenceNo,@ReferenceLineNo=@ReferenceLineNo;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_Preflight AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_Preflight
    @DeliverySessionId uniqueidentifier,
    @CanConfirm bit OUTPUT,
    @EmitDetails bit=1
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

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('140',N'Delivery location-native posting adapter and session preflight');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='140';
GO
