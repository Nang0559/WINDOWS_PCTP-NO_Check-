/* Rollback 416 bằng thay thế NGƯỢC từng anchor (không chép đè từ FVN_Fix416Backup, để không xóa thay đổi về sau như 426).
   CẢNH BÁO: đưa lại lỗi C-01 (giữ/xuất không theo Slot). Sau rollback, mã có tồn ở nhiều Slot có thể lỗi 58443 khi xác nhận.
   Muốn chạy phải đặt trong cùng session: EXEC sys.sp_set_session_context N'FVN_ACCEPT_ROLLBACK_416',1; */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET ANSI_WARNINGS ON; SET ANSI_PADDING ON; SET CONCAT_NULL_YIELDS_NULL ON;
GO
IF OBJECT_ID('tempdb..#FvnGuard') IS NOT NULL DROP PROCEDURE #FvnGuard;
GO
/* Fail-closed. Mặc định là server đích thật. Ở bản sao, đặt trước trong CÙNG session:
   EXEC sys.sp_set_session_context N'FVN_TARGET_IP',N'<ip bản sao>';
   EXEC sys.sp_set_session_context N'FVN_TARGET_PORT',<port>;
   EXEC sys.sp_set_session_context N'FVN_TARGET_DB',N'<tên DB bản sao>'; */
CREATE PROCEDURE #FvnGuard AS
BEGIN
    DECLARE @Ip nvarchar(48)=CONVERT(nvarchar(48),CONNECTIONPROPERTY('local_net_address')),
            @Port int=CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),
            @XIp nvarchar(48)=ISNULL(CONVERT(nvarchar(48),SESSION_CONTEXT(N'FVN_TARGET_IP')),N'192.168.200.14'),
            @XPort int=ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TARGET_PORT')),63650),
            @XDb sysname=ISNULL(CONVERT(sysname,SESSION_CONTEXT(N'FVN_TARGET_DB')),N'FVN_PCTP'),
            @Msg nvarchar(400);
    /* port > 32767 có thể trả về số âm (63650 -> -1886) */
    IF @Port<0 SET @Port=@Port+65536;
    IF @Ip IS NULL OR @Port IS NULL OR @Ip<>@XIp OR @Port<>@XPort OR DB_NAME()<>@XDb
    BEGIN
        SET @Msg=CONCAT(N'Sai đích: ip=',ISNULL(@Ip,N'NULL'),N', port=',ISNULL(CONVERT(nvarchar(12),@Port),N'NULL'),N', db=',DB_NAME(),N'. Kết nối bằng TCP.');
        THROW 68900,@Msg,1;
    END;
END;
GO
IF OBJECT_ID('tempdb..#FvnReplace') IS NOT NULL DROP PROCEDURE #FvnReplace;
IF OBJECT_ID('tempdb..#FvnExpect') IS NOT NULL DROP PROCEDURE #FvnExpect;
IF OBJECT_ID('tempdb..#FvnBackup') IS NOT NULL DROP PROCEDURE #FvnBackup;
IF OBJECT_ID('tempdb..#FvnSeal') IS NOT NULL DROP PROCEDURE #FvnSeal;
GO
/* Thay đoạn text, số lần khớp phải đúng @N */
CREATE PROCEDURE #FvnReplace @Name nvarchar(400),@Old nvarchar(max),@New nvarchar(max),@N int AS
BEGIN
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@P int,@Q int,@Msg nvarchar(2048);
    IF @Def IS NULL OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>@N
    BEGIN SET @Msg=LEFT(CONCAT(N'Anchor mismatch trong ',@Name,N': ',@Old),2000); THROW 68901,@Msg,1; END;
    SET @Def=REPLACE(@Def,@Old,@New);
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' OR SUBSTRING(@Def,@Q,7)=N'TRIGGER' OR SUBSTRING(@Def,@Q,4)=N'VIEW' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P=0 THROW 68902,N'Không tìm thấy header CREATE.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
GO
/* Định nghĩa đang chạy phải trùng bản mong đợi (bỏ qua khoảng trắng và CREATE/ALTER) */
CREATE PROCEDURE #FvnExpect @Name nvarchar(400),@Expected nvarchar(max) AS
BEGIN
    DECLARE @D nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@E nvarchar(max)=@Expected,@K sysname=OBJECT_NAME(OBJECT_ID(@Name)),@Msg nvarchar(2048);
    SET @D=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@D,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N''); SET @E=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@E,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N'');
    SET @D=SUBSTRING(@D,NULLIF(CHARINDEX(@K,@D),0),2147483647); SET @E=SUBSTRING(@E,NULLIF(CHARINDEX(@K,@E),0),2147483647);
    IF @D IS NULL OR @E IS NULL OR DATALENGTH(@D)<>DATALENGTH(@E) OR @D<>@E
    BEGIN SET @Msg=CONCAT(N'Định nghĩa ',@Name,N' khác bản mong đợi (đã bị sửa sau đó, ví dụ 426?). Dừng, so sánh thủ công.'); THROW 68903,@Msg,1; END;
END;
GO
CREATE PROCEDURE #FvnBackup @Ver varchar(10),@Name nvarchar(400) AS
BEGIN
    IF OBJECT_DEFINITION(OBJECT_ID(@Name)) IS NULL THROW 68904,N'Thiếu đối tượng cần backup.',1;
    INSERT MES.FVN_FixLo3Backup(MigrationVersion,ObjectName,DefinitionBefore)
    VALUES(@Ver,@Name,OBJECT_DEFINITION(OBJECT_ID(@Name)));
END;
GO
CREATE PROCEDURE #FvnSeal @Ver varchar(10) AS
    UPDATE MES.FVN_FixLo3Backup SET DefinitionAfter=OBJECT_DEFINITION(OBJECT_ID(ObjectName)) WHERE MigrationVersion=@Ver;
GO
EXEC #FvnGuard;
IF ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_ACCEPT_ROLLBACK_416')),0)<>1 THROW 68920,N'Chưa đặt FVN_ACCEPT_ROLLBACK_416=1.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='416') THROW 68921,N'416 không có trong ledger (đã rollback?).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('430','431','432','433'))
    THROW 68922,N'Rollback 433 -> 430 trước.',1;
BEGIN TRANSACTION;
IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation WITH(TABLOCKX,HOLDLOCK) WHERE AllocationStatus='ALLOCATED')
    THROW 68923,N'Còn allocation ALLOCATED: xác nhận hoặc hủy phiên trước.',1;
EXEC #FvnExpect N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'CREATE PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (   /* H-01: chi cac Slot that su bi phien nay ISSUE */
        SELECT SiteCode,PartNo,MaterialLotId,FromSlotId AS SlotId,SUM(CONVERT(decimal(19,6),Quantity)) AS Issued
        FROM MES.FVN_InventoryTransaction
        WHERE ReferenceType=''DELIVERY'' AND ReferenceNo=CONVERT(nvarchar(36),@DeliverySessionId)
          AND MovementType=''ISSUE'' AND FromSlotId>0
        GROUP BY SiteCode,PartNo,MaterialLotId,FromSlotId
    ), r AS
    (
        SELECT sl.SlotLotId,sl.SiteCode,sl.SlotId,sl.ItemCode,sl.MaterialLotId,sl.ImportDate,
               CONVERT(decimal(19,6),sl.Quantity) AS Qty,k.Issued,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                JOIN MES.FVN_DeliveryScan c ON c.DeliveryScanId=a.DeliveryScanId
                                WHERE a.DeliverySessionId=@DeliverySessionId AND a.MaterialLotId=sl.MaterialLotId
                                  AND c.QrPayload=sl.QrData) THEN 0 ELSE 1 END AS ScanRank /* H-02 */
        FROM k
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
        WHERE sl.PhieuStatus=0 AND sl.Quantity>0 /* H-02 */
    ), s AS
    (
        SELECT r.SlotLotId,r.Qty,r.Issued,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId
                   ORDER BY r.ScanRank,r.ImportDate,r.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
                        WHERE b.SiteCode=r.SiteCode AND b.PartNo=r.ItemCode AND b.MaterialLotId=r.MaterialLotId
                          AND b.SlotId=r.SlotId AND b.StockState<>''QUARANTINE''),0) AS Diff
        FROM r
    ), e AS
    (   /* khong tru qua so phien nay da xuat khoi Slot; C# da pick truoc thi Diff<=0 */
        SELECT SlotLotId,Qty,Cum,CASE WHEN Diff<Issued THEN Diff ELSE Issued END AS Excess FROM s
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM e WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;';
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL,@FromSlotId=@FromSlot;',N'@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'SET @TxnId=NULL; SET @FromSlot=NULLIF(@SlotId,0);',N'SET @TxnId=NULL;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'AND SlotId=@SlotId AND ReservedQty>=@Qty AND OnHandQty>=@Qty;',N'AND ReservedQty>=@Qty AND OnHandQty>=@Qty;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'@AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty,@SlotId;',N'@AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'MaterialLotId,LocationNo,StockState,AllocatedQty,SlotId',N'MaterialLotId,LocationNo,StockState,AllocatedQty',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Confirm',N'@Qty decimal(19,6),@TxnId bigint,@SlotId int,@FromSlot int,',N'@Qty decimal(19,6),@TxnId bigint,',1;
EXEC #FvnReplace N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState AND q.SlotId=b.SlotId;',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;',1;
EXEC #FvnReplace N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',1;
EXEC #FvnReplace N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_CancelSession',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState AND q.SlotId=b.SlotId;',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_CancelSession',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_CancelSession',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) AS Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) AS Qty',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Preflight',N'AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState AND b.SlotId=a.SlotId',N'AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Preflight',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_Preflight',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'@LotId,@Loc,@State,@SlotId,@Pick,''ALLOCATED'',@ScannedBy);',N'@LotId,@Loc,@State,@Pick,''ALLOCATED'',@ScannedBy);',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus,CreatedBy)',N'MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'AND LocationNo=@Loc AND StockState=@State AND SlotId=@SlotId',N'AND LocationNo=@Loc AND StockState=@State',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'FETCH NEXT FROM balc INTO @Loc,@State,@SlotId;',N'FETCH NEXT FROM balc INTO @Loc,@State;',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'ORDER BY CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_SlotLot q WHERE q.SiteCode=b.SiteCode AND q.SlotId=b.SlotId AND q.MaterialLotId=b.MaterialLotId AND q.PhieuStatus=0 AND q.QrData=@QrPayload) THEN 0 ELSE 1 END,b.LocationNo,b.StockState,b.SlotId;',N'ORDER BY b.LocationNo,b.StockState;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'SELECT b.LocationNo,b.StockState,b.SlotId FROM MES.FVN_InventoryBalance b',N'SELECT b.LocationNo,b.StockState FROM MES.FVN_InventoryBalance b',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'@State varchar(16),@Avail decimal(19,6),@SlotId int;',N'@State varchar(16),@Avail decimal(19,6);',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'@LotId,@LocationNo,@StockState,@SlotId,@Pick,''ALLOCATED'',@ScannedBy);',N'@LotId,@LocationNo,@StockState,@Pick,''ALLOCATED'',@ScannedBy);',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus,CreatedBy)',N'MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState AND SlotId=@SlotId',N'AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@SlotId,@FifoAtUtc,@LotNo;',N'FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@FifoAtUtc,@LotNo;',2;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_SlotLot q WHERE q.SiteCode=b.SiteCode AND q.SlotId=b.SlotId AND q.MaterialLotId=b.MaterialLotId AND q.PhieuStatus=0 AND q.QrData=@QrPayload) THEN 0 ELSE 1 END,b.LocationNo,b.StockState,b.MaterialLotId,b.SlotId;',N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,b.LocationNo,b.StockState,b.MaterialLotId;',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'SELECT b.MaterialLotId,b.LocationNo,b.StockState,b.SlotId,',N'SELECT b.MaterialLotId,b.LocationNo,b.StockState,',1;
EXEC #FvnReplace N'MES.usp_FVN_Delivery_ScanAndAllocate',N'@Available decimal(19,6),@SlotId int,@FifoAtUtc datetime2(3),',N'@Available decimal(19,6),@FifoAtUtc datetime2(3),',1;
EXEC #FvnReplace N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'@ReferenceLineNo=@ReferenceLineNo,@FromSlotId=@FromSlotId;',N'@ReferenceLineNo=@ReferenceLineNo;',1;
EXEC #FvnReplace N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'@TransactionAtUtc datetime2(3)=NULL,@FromSlotId int=NULL',N'@TransactionAtUtc datetime2(3)=NULL',1;
EXEC(N'ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (
        SELECT DISTINCT SiteCode,PartNo,MaterialLotId,LocationNo FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus=''POSTED''
    ), s AS
    (
        SELECT sl.SlotLotId,CONVERT(decimal(19,6),sl.Quantity) AS Qty,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo
                   ORDER BY sl.ImportDate,sl.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=k.SiteCode
                   AND b.PartNo=k.PartNo AND b.MaterialLotId=k.MaterialLotId AND b.LocationNo=k.LocationNo),0) AS Excess
        FROM k
        JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=k.SiteCode AND m.LocationNo=k.LocationNo
             AND m.IsPrimary=1 AND m.IsActive=1
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=m.SiteCode AND sl.SlotId=m.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM s WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;');
/* Cột SlotId giữ lại (additive). Đổi tên bảng backup để có thể apply lại 416. */
IF OBJECT_ID(N'MES.FVN_Fix416Backup',N'U') IS NOT NULL
BEGIN
    DECLARE @New sysname=CONCAT(N'FVN_Fix416Backup_',FORMAT(SYSUTCDATETIME(),'yyyyMMddHHmmss'));
    EXEC sys.sp_rename N'MES.FVN_Fix416Backup',@New;
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='416';
COMMIT TRANSACTION;
PRINT N'Rollback 416 OK';
GO
