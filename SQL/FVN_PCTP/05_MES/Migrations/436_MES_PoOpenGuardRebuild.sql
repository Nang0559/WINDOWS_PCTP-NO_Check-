/* 436 - Viết lại PoOpenGuard theo quy tắc 329; lỗi nêu đúng điều kiện bị vi phạm.
   Một batch, một transaction. Chạy lại được. Rollback: Rollback/436_ROLLBACK.sql
   SSMS (F5) hoặc: sqlcmd -b -I -f 65001 */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET ANSI_WARNINGS ON; SET ANSI_PADDING ON; SET CONCAT_NULL_YIELDS_NULL ON;
/* Mặc định là server đích thật. Ở bản sao, đặt trước trong CÙNG session:
   EXEC sys.sp_set_session_context N'FVN_TARGET_IP',N'<ip bản sao>';
   EXEC sys.sp_set_session_context N'FVN_TARGET_PORT',<port>;
   EXEC sys.sp_set_session_context N'FVN_TARGET_DB',N'<tên DB bản sao>'; */
DECLARE @Ip nvarchar(48)=CONVERT(nvarchar(48),CONNECTIONPROPERTY('local_net_address')),
        @Port int=CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),
        @XIp nvarchar(48)=ISNULL(CONVERT(nvarchar(48),SESSION_CONTEXT(N'FVN_TARGET_IP')),N'192.168.200.14'),
        @XPort int=ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TARGET_PORT')),63650),
        @XDb sysname=ISNULL(CONVERT(sysname,SESSION_CONTEXT(N'FVN_TARGET_DB')),N'FVN_PCTP');
IF @Port<0 SET @Port=@Port+65536;
IF @Ip IS NULL OR @Port IS NULL OR @Ip<>@XIp OR @Port<>@XPort OR DB_NAME()<>@XDb
    THROW 68900,N'Sai đích (ip/port/db). Kết nối bằng TCP.',1;
IF @@TRANCOUNT<>0 THROW 67192,N'Đang có transaction mở.',1;
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR') IS NULL THROW 67191,N'Thiếu trigger (migration 329).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='436' AND MigrationName<>N'PoOpenGuard rebuild with failing rule')
    THROW 68912,N'Số 436 đã dùng cho việc khác.',1;

BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_FixLo3Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_FixLo3Backup(MigrationVersion varchar(10) NOT NULL,ObjectName nvarchar(400) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,DefinitionAfter nvarchar(max) NULL);
/* chỉ backup lần đầu để lần chạy lại không đè bản gốc */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_FixLo3Backup WHERE MigrationVersion='436')
    INSERT MES.FVN_FixLo3Backup(MigrationVersion,ObjectName,DefinitionBefore)
    VALUES('436',N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard')));

EXEC sys.sp_executesql N'ALTER TRIGGER MES.tr_FVN_ComponentReceiptLine_PoOpenGuard
ON MES.FVN_ComponentReceiptLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Msg nvarchar(2048);
    SELECT TOP(1) @Msg=CONCAT(N''PO '',x.PurchaseOrderNo,N'' không được ghi receipt: '',x.Why,
           N'' (status='',x.Status,N'', LOT='',x.LotNo,N'' #'',x.TemNo,N'').'')
    FROM
    (
        SELECT po.PurchaseOrderNo,po.Status,c.LotNo,c.TemNo,
        CASE
            WHEN po.Status IN(''RELEASED'',''PARTIALLY_RECEIVED'') THEN NULL
            WHEN po.Status<>''RECEIVED'' THEN N''PO chưa phát hành, đã đóng hoặc đã hủy''
            /* PO đã RECEIVED: chỉ cho bổ sung HU/tem/lịch giao của dòng đã ghi trong cùng lần nhận. */
            WHEN d.ComponentReceiptLineId IS NULL THEN N''thêm receipt mới khi PO đã nhận đủ''
            WHEN ISNULL(d.InventoryTransactionId,0)<>ISNULL(i.InventoryTransactionId,0) THEN N''đổi InventoryTransactionId''
            WHEN ISNULL(d.ComponentLotId,0)<>ISNULL(i.ComponentLotId,0) THEN N''đổi ComponentLotId''
            WHEN ISNULL(d.ComponentReceiptId,0)<>ISNULL(i.ComponentReceiptId,0) THEN N''đổi ComponentReceiptId''
            WHEN ISNULL(d.MaterialLotId,0)<>ISNULL(i.MaterialLotId,0) THEN N''đổi MaterialLotId''
            WHEN ISNULL(d.SiteCode,N'''')<>ISNULL(i.SiteCode,N'''') THEN N''đổi SiteCode''
            WHEN ISNULL(d.PartNo,N'''')<>ISNULL(i.PartNo,N'''') THEN N''đổi PartNo''
            WHEN ISNULL(d.ReceivedQty,-1)<>ISNULL(i.ReceivedQty,-1) THEN N''đổi ReceivedQty''
            WHEN ISNULL(d.TargetSlotId,0)<>ISNULL(i.TargetSlotId,0) THEN N''đổi TargetSlotId''
            WHEN ISNULL(d.QrPayload,N'''')<>ISNULL(i.QrPayload,N'''') THEN N''đổi QrPayload''
            WHEN ISNULL(d.IdempotencyKey,N'''')<>ISNULL(i.IdempotencyKey,N'''') THEN N''đổi IdempotencyKey''
            WHEN ISNULL(d.ReceivedAtUtc,CONVERT(datetime2(3),''19000101''))<>ISNULL(i.ReceivedAtUtc,CONVERT(datetime2(3),''19000101'')) THEN N''đổi ReceivedAtUtc''
            WHEN d.DeliveryScheduleId IS NOT NULL AND ISNULL(i.DeliveryScheduleId,0)<>d.DeliveryScheduleId THEN N''đổi lịch giao''
            WHEN d.ReceivedHandlingUnitId IS NOT NULL AND ISNULL(i.ReceivedHandlingUnitId,0)<>d.ReceivedHandlingUnitId THEN N''đổi HU đã nhận''
            WHEN d.ReceivedLabelPrintId IS NOT NULL AND ISNULL(i.ReceivedLabelPrintId,0)<>d.ReceivedLabelPrintId THEN N''đổi bản in tem''
            WHEN i.ReceivedHandlingUnitId IS NOT NULL AND NOT EXISTS
                 (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                  WHERE a.ComponentReceiptLineId=i.ComponentReceiptLineId
                    AND a.ReceivedHandlingUnitId=i.ReceivedHandlingUnitId
                    AND ISNULL(a.LabelPrintId,0)=ISNULL(i.ReceivedLabelPrintId,0)) THEN N''HU không khớp bảng allocation''
            WHEN i.ReceivedLabelPrintId IS NOT NULL AND NOT EXISTS
                 (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
                  WHERE a.ComponentReceiptLineId=i.ComponentReceiptLineId
                    AND a.LabelPrintId=i.ReceivedLabelPrintId) THEN N''bản in tem không khớp bảng allocation''
        END AS Why
        FROM inserted i
        JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=i.ComponentLotId
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        LEFT JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId
    ) x
    WHERE x.Why IS NOT NULL;
    IF @Msg IS NOT NULL THROW 62910,@Msg,1;
END;';

UPDATE MES.FVN_FixLo3Backup SET DefinitionAfter=OBJECT_DEFINITION(OBJECT_ID(ObjectName)) WHERE MigrationVersion='436';
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='436')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('436',N'PoOpenGuard rebuild with failing rule');
COMMIT TRANSACTION;
PRINT N'436 OK';
