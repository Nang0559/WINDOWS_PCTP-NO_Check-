/*
 Migration 317 - WP5: cổng FIFO của 240 cho quét giao HU NHIỀU LOT.
 Vì sao: usp_FVN_Delivery_ScanAndAllocate chặn (THROW 61710) khi quét một LOT/HU mà còn LOT cũ hơn của cùng mã chưa lấy hết, nhưng chỉ cho mã có
 dbo.FVN_ItemFifoConfig.EnforceFifo=1. HU nhiều LOT đi qua usp_FVN_Delivery_ScanMultiLotHandlingUnit (312/314) nên BỎ QUA cổng này: ghép LOT mới lên
 cùng LOT cũ vào một HU là cách né FIFO. 317 chèn đúng cổng đó (cùng điều kiện, cùng mã lỗi 61710) trước khi đánh dấu lượt quét ALLOCATED.
 Quyết định: FIFO được kiểm ở SQL khi giao (chặn); màn Ghép LOT vẫn chỉ cảnh báo (người ghép thấy sớm, không chặn việc ghép).
 Không đổi số lượng / tồn / giữ chỗ / cờ / Phase 1. Chỉ vá tại chỗ MỘT thủ tục có điểm neo bắt buộc; thiếu điểm neo thì dừng.
 Cần 312, 314, 316. THROW 63200-63219. SQL Server 2016 RTM, không CREATE OR ALTER. Chưa chạy thử trên SQL Server. Rollback: Rollback/317_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63200,N'Migration 317 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='312')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='316')
    THROW 63201,N'Cần migration 312, 314 và 316 trước 317.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='317') THROW 63202,N'Migration 317 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P') IS NULL OR OBJECT_ID(N'dbo.FVN_ItemFifoConfig',N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance') IS NULL
    THROW 63203,N'Thiếu thủ tục quét HU nhiều LOT, dbo.FVN_ItemFifoConfig hoặc MES.vw_FVN_InventoryLotBalance.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')),
            @Anchor nvarchar(400)=N'UPDATE MES.FVN_DeliveryScan SET ScanStatus=''ALLOCATED'',ValidationCode=''OK'',ValidationMessage=NULL WHERE DeliveryScanId=@DeliveryScanId;',
            @Gate nvarchar(max)=N'/* 317 */
        IF EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@HuPart AND fc.EnforceFifo=1)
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
            WHERE b2.SiteCode=@Site AND b2.PartNo=@HuPart AND b2.StockState IN(''AVAILABLE'',''FG'')
              AND b2.OnHandQty>b2.ReservedQty AND l2.FifoAtUtc<@FifoChosenAt
              AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a2 WHERE a2.DeliveryScanId=@DeliveryScanId AND a2.MaterialLotId=b2.MaterialLotId)
            ORDER BY l2.FifoAtUtc,l2.LotNo;
            IF @FifoOlderLot IS NOT NULL
            BEGIN
                SET @FifoMsg=CONCAT(N''FIFO: còn LOT cũ hơn '',RTRIM(@FifoOlderLot),N'' của cùng mã nhà máy chưa lấy hết; HU nhiều LOT này chứa LOT mới hơn nên không được giao. Giao LOT cũ trước.'');
                THROW 61710,@FifoMsg,1;
            END;
        END;
        /* /317 */
        ';
    IF @Def IS NULL THROW 63204,N'Không đọc được định nghĩa usp_FVN_Delivery_ScanMultiLotHandlingUnit.',1;
    IF CHARINDEX(N'/* 317 */',@Def)>0 THROW 63205,N'Thủ tục quét HU nhiều LOT đã được vá 317.',1;
    IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Anchor,N'')))/DATALENGTH(@Anchor)<>1
        THROW 63206,N'Không tìm thấy đúng một điểm neo (UPDATE FVN_DeliveryScan ... ALLOCATED) trong usp_FVN_Delivery_ScanMultiLotHandlingUnit.',1;
    SET @Def=REPLACE(@Def,@Anchor,@Gate+@Anchor);
    DECLARE @Hdr int=PATINDEX(N'%CREATE%PROC%',LEFT(@Def,400));
    IF @Hdr>0 SET @Def=STUFF(@Def,@Hdr,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%PROC%',LEFT(@Def,400))=0 THROW 63207,N'Không xác định được CREATE/ALTER PROCEDURE của thủ tục quét HU nhiều LOT.',1;
    EXEC sys.sp_executesql @Def;
    IF CHARINDEX(N'/* 317 */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')))=0
        THROW 63208,N'Post-check 317 thất bại: thủ tục chưa chứa cổng FIFO.',1;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('317',N'WP5 delivery: FIFO gate (61710) for multi-LOT HU scan');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='317';
GO
