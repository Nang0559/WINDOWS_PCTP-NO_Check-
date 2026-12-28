/* 90 - CHỈ ĐỌC. Chạy trước và sau khi vá. */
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
EXEC #FvnGuard;
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion>='412' ORDER BY MigrationVersion;
SELECT PhieuStatus,COUNT(*) AS SoDong,SUM(Quantity) AS SL,SUM(CASE WHEN MaterialLotId IS NULL THEN 1 ELSE 0 END) AS NullLot
FROM dbo.FVN_SlotLot GROUP BY PhieuStatus;
/* Lệch có sẵn: các dòng này sẽ bị 430 chặn (68454) khi giao */
SELECT s.SiteCode,s.SlotId,s.ItemCode,s.MaterialLotId,s.SlotQty,ISNULL(b.Qty,0) AS MesQty
FROM (SELECT SiteCode,SlotId,ItemCode,MaterialLotId,SUM(Quantity) AS SlotQty FROM dbo.FVN_SlotLot
      WHERE ISNULL(PhieuStatus,0)=0 GROUP BY SiteCode,SlotId,ItemCode,MaterialLotId) s
OUTER APPLY (SELECT SUM(OnHandQty) AS Qty FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=s.SiteCode AND b.SlotId=s.SlotId
             AND b.PartNo=s.ItemCode AND b.MaterialLotId=s.MaterialLotId AND b.StockState<>'QUARANTINE') b
WHERE s.SlotQty>ISNULL(b.Qty,0) ORDER BY s.SiteCode,s.SlotId;
SELECT SlotId,SiteCode,COUNT(*) AS ReservedRows FROM MES.FVN_InventoryBalance WHERE ReservedQty>0 GROUP BY SlotId,SiteCode;
SELECT N'DocQrCode VN2W' AS Muc,COUNT(*) AS SoDong FROM dbo.FVN_DocQrCode WHERE SiteCode=N'VN2W' OR CustomerNo=N'VN2W';
SELECT name,is_disabled FROM sys.triggers WHERE name LIKE N'tr[_]FVN[_]%' AND (name LIKE N'%Fence' OR name LIKE N'%Guard');
GO
