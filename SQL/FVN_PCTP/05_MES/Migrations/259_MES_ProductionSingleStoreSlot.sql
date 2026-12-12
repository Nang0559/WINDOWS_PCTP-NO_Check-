/*
 Migration 259: công đoạn sản xuất chỉ còn MỘT "Slot lưu (30-WIP)", để trống được; không nhập Slot đầu vào nữa.
 Prerequisites: 212, 248.
   - Slot đầu vào: công đoạn trước VIA_WIP thì tự lấy đúng Slot mà công đoạn trước đã lưu (vẫn kiểm đủ số lượng).
   - Slot lưu để trống:
       công đoạn cuối và part có Location MANUFACTURING READY trên IFS (245): Slot WIP đã gắn Location đó (ưu tiên A0).
         Chưa có Slot nào gắn Location đó thì vẫn báo lỗi 53441 (không tự bỏ sang A0, để không lệch IFS).
       còn lại: Slot A0 của khu WIP.
 Patched in place: MES.usp_FVN_ProductionOperation_Complete (hai đoạn, mỗi đoạn đúng 1 lần). Quy tắc 53446 của 248 giữ nguyên.
 THROW 61800-61805. SQL Server 2016. Re-runnable. Rollback: Rollback/259_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61800,N'Migration 259 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('212','248'))<>2
    THROW 61801,N'Phải có migration 212 và 248 trước migration 259.',1;
GO
IF OBJECT_ID(N'MES.ufn_FVN_DefaultWipSlot',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_DefaultWipSlot() RETURNS int AS BEGIN RETURN NULL; END;');
GO
ALTER FUNCTION MES.ufn_FVN_DefaultWipSlot(@SiteCode nvarchar(30), @PartNo nvarchar(100), @IsFinal bit)
RETURNS int
AS
BEGIN
    DECLARE @Location nvarchar(100), @SlotId int;
    IF @IsFinal=1
        SELECT @Location=ReceiptLocationNo FROM MES.vw_FVN_PartProductionReceiptDestination
        WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND ReceiptStatus='READY';

    SELECT TOP(1) @SlotId=SlotId
    FROM MES.vw_FVN_SlotMesLocationStatus
    WHERE SiteCode=@SiteCode AND AreaCode='WIP' AND MapStatus='READY'
      AND ((@Location IS NOT NULL AND LocationNo=@Location) OR (@Location IS NULL AND IsVirtualA0=1))
    ORDER BY IsVirtualA0 DESC, SlotId;
    RETURN @SlotId;
END;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete',N'P'));
    IF @d IS NULL THROW 61802,N'Không đọc được MES.usp_FVN_ProductionOperation_Complete.',1;
    IF CHARINDEX(N'/*G259Out*/',@d)=0
    BEGIN
        DECLARE @Old1 nvarchar(600)=N'IF @InputSlotId IS NULL THROW 53438';
        DECLARE @New1 nvarchar(600)=N'IF @InputSlotId IS NULL /*G259In*/ SELECT @InputSlotId=OutputSlotId FROM MES.FVN_ProductionOperationExecution WHERE OperationExecutionId=@PrevExecutionId;
     IF @InputSlotId IS NULL THROW 53438';
        DECLARE @Old2 nvarchar(600)=N'IF @OutputSlotId IS NULL THROW 53441';
        DECLARE @New2 nvarchar(600)=N'IF @OutputSlotId IS NULL /*G259Out*/ SET @OutputSlotId=MES.ufn_FVN_DefaultWipSlot(@Site,@Part,CASE WHEN @NextStepId IS NULL THEN 1 ELSE 0 END);
    IF @OutputSlotId IS NULL THROW 53441';
        IF (DATALENGTH(@d)-DATALENGTH(REPLACE(@d,@Old1,N'')))/DATALENGTH(@Old1)<>1
            THROW 61803,N'Không tìm thấy đúng 1 đoạn Slot đầu vào. Dừng để tránh sửa nhầm.',1;
        SET @d=REPLACE(@d,@Old1,@New1);
        IF (DATALENGTH(@d)-DATALENGTH(REPLACE(@d,@Old2,N'')))/DATALENGTH(@Old2)<>1
            THROW 61804,N'Không tìm thấy đúng 1 đoạn Slot đầu ra. Dừng để tránh sửa nhầm.',1;
        SET @d=REPLACE(@d,@Old2,@New2);
        DECLARE @At int=CHARINDEX(N'CREATE',@d);
        IF @At=0 THROW 61805,N'Không tìm thấy CREATE trong định nghĩa.',1;
        SET @d=STUFF(@d,@At,6,N'ALTER');
        EXEC sys.sp_executesql @d;
    END;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='259')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('259',N'Operation complete: one optional store slot, input slot derived');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='259';
-- Part có Location MANUFACTURING READY nhưng chưa có Slot WIP nào gắn Location đó (cần Map Slot trước khi hoàn thành công đoạn cuối).
SELECT d.SiteCode, d.ReceiptLocationNo, d.ReceiptIfsWarehouseCode, COUNT(*) AS PartCount
FROM MES.vw_FVN_PartProductionReceiptDestination d
WHERE d.ReceiptStatus='READY'
  AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_SlotMesLocationStatus s
                 WHERE s.SiteCode=d.SiteCode AND s.LocationNo=d.ReceiptLocationNo AND s.AreaCode='WIP' AND s.MapStatus='READY')
GROUP BY d.SiteCode, d.ReceiptLocationNo, d.ReceiptIfsWarehouseCode
ORDER BY d.SiteCode, d.ReceiptLocationNo;
GO
