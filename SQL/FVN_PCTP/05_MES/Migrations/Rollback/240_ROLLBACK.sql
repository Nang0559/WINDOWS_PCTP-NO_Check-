/* Rollback 240: remove the FIFO gate from MES.usp_FVN_Delivery_ScanAndAllocate (patched in place by migration 240). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61711,N'Rollback 240 chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),
            @Gate nvarchar(max)=N'

        /* 240: configured FIFO also for QR/HU scans that name a specific LOT. The cursor above is FIFO only when no LOT is named;
           a named LOT/handling unit used to skip FIFO. Enforced only for parts with EnforceFifo=1 in dbo.FVN_ItemFifoConfig. */
        IF EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)
        BEGIN
            DECLARE @FifoChosenAt datetime2(3),@FifoOlderLot nvarchar(120),@FifoMsg nvarchar(2048);
            SELECT @FifoChosenAt=MAX(l.FifoAtUtc)
            FROM MES.FVN_DeliveryAllocation a
            INNER JOIN MES.vw_FVN_InventoryLotBalance l ON l.SiteCode=a.SiteCode AND l.PartNo=a.PartNo AND l.MaterialLotId=a.MaterialLotId
            WHERE a.DeliveryScanId=@DeliveryScanId;
            SELECT TOP(1) @FifoOlderLot=l2.LotNo
            FROM MES.FVN_InventoryBalance b2
            INNER JOIN MES.vw_FVN_InventoryLotBalance l2 ON l2.SiteCode=b2.SiteCode AND l2.PartNo=b2.PartNo AND l2.MaterialLotId=b2.MaterialLotId
            INNER JOIN MES.FVN_IfsInventoryLocation loc2 ON loc2.SiteCode=b2.SiteCode AND loc2.LocationNo=b2.LocationNo AND loc2.IsActive=1
            WHERE b2.SiteCode=@SiteCode AND b2.PartNo=@PartNo AND b2.StockState IN(''AVAILABLE'',''FG'')
              AND b2.OnHandQty>b2.ReservedQty AND l2.FifoAtUtc<@FifoChosenAt
              AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a2
                             WHERE a2.DeliveryScanId=@DeliveryScanId AND a2.MaterialLotId=b2.MaterialLotId)
            ORDER BY l2.FifoAtUtc,l2.LotNo;
            IF @FifoOlderLot IS NOT NULL
            BEGIN
                SET @FifoMsg=CONCAT(N''FIFO: còn LOT cũ hơn '',RTRIM(@FifoOlderLot),N'' của cùng mã nhà máy chưa lấy hết; không được lấy LOT mới hơn. Hãy quét/lấy LOT cũ trước (hoặc tách tem cũ nếu không vừa số lượng).'');
                THROW 61710,@FifoMsg,1;
            END;
        END;';
    IF CHARINDEX(N'THROW 61710',@Definition)>0
    BEGIN
        IF CHARINDEX(@Gate,@Definition)=0
            THROW 61718,N'Không tìm thấy đúng khối FIFO của migration 240 (đã bị sửa tay?). Dừng.',1;
        SET @Definition=REPLACE(@Definition,@Gate,N'');
        IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        ELSE IF CHARINDEX(N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        EXEC sys.sp_executesql @Definition;
    END;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='240';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
