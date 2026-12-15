/*
 Migration 240: configured FIFO for MES delivery session scans that name a LOT or a handling unit.
 Prerequisites: 176 (current MES.usp_FVN_Delivery_ScanAndAllocate), 239.
 Before: a QR with a LOT (FVN-HU tem thùng or a LOT in the payload) reserved exactly that LOT with no FIFO check; only QR without a LOT was FIFO.
 After: for parts with EnforceFifo=1 in dbo.FVN_ItemFifoConfig, if any OLDER available LOT (canonical FifoAtUtc) of the same factory part
        was not taken by this scan, the scan is rejected with 61710 and the reservation is rolled back (same transaction).
 The procedure is patched in place after the 58325 check (as 176 did) so the LOT filters of 166/172/176 stay untouched.
 Not changed: parts without a rule stay unrestricted (configured FIFO only). THROW 61710-61713. Rollback: Rollback/240_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61711,N'Migration 240 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='239') THROW 61712,N'Phải có migration 239 trước migration 240.',1;
IF OBJECT_ID(N'dbo.FVN_ItemFifoConfig',N'U') IS NULL OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NULL
    THROW 61713,N'Thiếu dbo.FVN_ItemFifoConfig hoặc MES.vw_FVN_InventoryLotBalance.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),
            @Needle nvarchar(400)=N'THROW 58325,N''Canonical inventory is insufficient for the requested scan quantity; reservation rolled back.'',1;',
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
    IF @Definition IS NULL THROW 61714,N'Không đọc được định nghĩa Delivery_ScanAndAllocate.',1;
    IF CHARINDEX(N'THROW 61710',@Definition)=0
    BEGIN
        IF (DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@Needle,N'')))/DATALENGTH(@Needle)<>1
            THROW 61715,N'Không khớp đúng 1 anchor THROW 58325. Dừng để tránh sửa nhầm procedure.',1;
        SET @Definition=REPLACE(@Definition,@Needle,@Needle+@Gate);
        IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        ELSE IF CHARINDEX(N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        IF CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)=0
            THROW 61716,N'Không chuyển được định nghĩa sang ALTER PROCEDURE.',1;
        EXEC sys.sp_executesql @Definition;
    END;
    IF CHARINDEX(N'THROW 61710',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')))=0
        THROW 61717,N'Post-check migration 240 thất bại; không ghi ledger.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='240')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('240',N'Delivery session scan: configured FIFO also for named LOT / handling unit');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='240';
GO
