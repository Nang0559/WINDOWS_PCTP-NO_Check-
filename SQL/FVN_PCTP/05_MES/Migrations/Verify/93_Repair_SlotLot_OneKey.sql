/* Sửa MỘT khóa SlotLot theo tồn MES. Mặc định chạy thử (@Apply=0) rồi rollback. Chỉ chạy sau 434.
   CHỈ dùng khi đã đếm thực tế và xác nhận tồn MES đúng; nếu MES sai thì dùng đợt kiểm kê. */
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
DECLARE @Site nvarchar(30)=N'VN2W',@SlotId int=209,@MaterialLotId bigint=656,@Quarantine bit=0,
        @Apply bit=0,
        @PhysicalQty decimal(19,6)=NULL,   /* bắt buộc khi @Apply=1: số đếm thực tế */
        @AllowAdd bit=0;                   /* 1 = được thêm dòng khi SlotLot thiếu */
DECLARE @Part nvarchar(100),@Mes decimal(19,6),@Res decimal(19,6),@Max decimal(19,6);
SELECT @Part=PartNo FROM MES.FVN_MaterialLot WHERE SiteCode=@Site AND MaterialLotId=@MaterialLotId;
IF EXISTS(SELECT 1 FROM MES.vw_FVN_StocktakeFrozenSlot WHERE SiteCode=@Site AND SlotId=@SlotId)
    THROW 59670,N'Slot đang đóng kiểm kê.',1;
BEGIN TRANSACTION;
SELECT @Mes=ISNULL(SUM(OnHandQty),0) FROM MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
WHERE SiteCode=@Site AND SlotId=@SlotId AND PartNo=@Part AND MaterialLotId=@MaterialLotId
  AND CASE WHEN StockState='QUARANTINE' THEN 1 ELSE 0 END=@Quarantine;
IF @Apply=1 AND (@PhysicalQty IS NULL OR @PhysicalQty<>@Mes) THROW 59671,N'Số đếm thực tế chưa nhập hoặc khác tồn MES: không sửa SlotLot.',1;
SELECT 'BEFORE' AS Step,@Mes AS MesQty,SlotLotId,Quantity,PhieuStatus,QrData FROM dbo.FVN_SlotLot WHERE SiteCode=@Site AND SlotId=@SlotId AND MaterialLotId=@MaterialLotId;
SET @Max=CASE WHEN @AllowAdd=1 THEN @Mes ELSE 0 END;
EXEC MES.usp_FVN_SlotLot_ProjectKey @Site,@SlotId,@Part,@MaterialLotId,@Quarantine,@Max,N'REPAIR-434',@Res OUTPUT;
SELECT 'AFTER' AS Step,@Res AS ResidualQty,SlotLotId,Quantity,PhieuStatus,QrData FROM dbo.FVN_SlotLot WHERE SiteCode=@Site AND SlotId=@SlotId AND MaterialLotId=@MaterialLotId;
IF @Apply=1 COMMIT TRANSACTION; ELSE ROLLBACK TRANSACTION;
PRINT CASE WHEN @Apply=1 THEN N'ĐÃ GHI' ELSE N'CHẠY THỬ - đã rollback' END;
GO
