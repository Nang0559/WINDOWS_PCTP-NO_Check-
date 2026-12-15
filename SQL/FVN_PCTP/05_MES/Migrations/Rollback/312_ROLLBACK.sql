/* Rollback 312. Từ chối nếu đã có liên kết dòng giao - chứng từ ghép HU hoặc lượt quét giao HU nhiều LOT (dữ liệu truy vết / giữ chỗ).
   Gỡ phần vá tại chỗ bằng đúng chuỗi đã chèn; view IsFree: chạy lại phần view của 290 nếu cần; Targets: chạy lại 304 nếu cần. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62520,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryLineHuMerge',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryLineHuMerge)
    THROW 62521,N'Đã có liên kết dòng giao - chứng từ ghép HU; không rollback để không mất truy vết.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan s WHERE s.HandlingUnitId IS NOT NULL
          AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=s.HandlingUnitId)>1)
    THROW 62522,N'Đã có lượt quét giao HU nhiều LOT; không rollback.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Scan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),@s int,@e int;
    SET @s=CHARINDEX(N'/* 312 */',@Scan);
    IF @s>0
    BEGIN
        SET @e=CHARINDEX(N'DECLARE @QrHash binary(32)',@Scan,@s);
        IF @e=0 THROW 62523,N'Không tìm thấy khối chèn 312 trong ScanAndAllocate.',1;
        SET @Scan=STUFF(@Scan,@s,@e-@s,N'');
        DECLARE @Hdr_Scan int=PATINDEX(N'%CREATE%PROC%%',LEFT(@Scan,400));
    IF @Hdr_Scan>0 SET @Scan=STUFF(@Scan,@Hdr_Scan,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%PROC%%',LEFT(@Scan,400))=0 THROW 62533,N'Không xác định được CREATE/ALTER PROCEDURE của định nghĩa cần vá.',1;
        EXEC sys.sp_executesql @Scan;
    END;
    DECLARE @Trg nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR'));
    IF CHARINDEX(N'/* 312 */',@Trg)>0
    BEGIN
        SET @Trg=REPLACE(@Trg,N's.ScanQty<>(SELECT SUM(c2.PackedQty) FROM MES.FVN_HandlingUnitContent c2 WHERE c2.HandlingUnitId=s.HandlingUnitId) /* 312 */',N's.ScanQty<>c.PackedQty');
        SET @Trg=REPLACE(@Trg,N'a.AllocationStatus=''POSTED''),0)<>(SELECT SUM(c3.PackedQty) FROM MES.FVN_HandlingUnitContent c3 WHERE c3.HandlingUnitId=s.HandlingUnitId) /* 312 */',N'a.AllocationStatus=''POSTED''),0)<>c.PackedQty');
        IF CHARINDEX(N'/* 312 */',@Trg)>0 THROW 62524,N'Không gỡ hết phần vá 312 khỏi trigger.',1;
        DECLARE @Hdr_Trg int=PATINDEX(N'%CREATE%TRIGGER%%',LEFT(@Trg,400));
    IF @Hdr_Trg>0 SET @Trg=STUFF(@Trg,@Hdr_Trg,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%TRIGGER%%',LEFT(@Trg,400))=0 THROW 62534,N'Không xác định được CREATE/ALTER TRIGGER của định nghĩa cần vá.',1;
        EXEC sys.sp_executesql @Trg;
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit;
DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_RecordHuMerge;
DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_FgCombinePicks;
DROP TABLE IF EXISTS MES.FVN_DeliveryLineHuMerge;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='312';
GO
