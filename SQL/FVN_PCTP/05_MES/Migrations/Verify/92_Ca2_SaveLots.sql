/* 92 - Ca 2: usp_FVN_Slot_SaveLots trên Slot thật (mặc định 221), seed thêm 1 dòng PhieuStatus=3 rồi ROLLBACK. CHỈ bản sao.
   Trước 431: FAIL (dòng cách ly bị xóa). Sau 431: PASS. */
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
IF ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TEST_COPY')),0)<>1
    THROW 68950,N'Chỉ chạy trên bản sao: EXEC sys.sp_set_session_context N''FVN_TEST_COPY'',1;',1;
IF @@TRANCOUNT<>0 THROW 68951,N'Đóng transaction đang mở trước.',1;
DECLARE @Site nvarchar(30),@SlotId int=221,@Cols nvarchar(max),@Sel nvarchar(max),@Sql nvarchar(max),
        @Before int,@After int,@AvailB decimal(19,6),@AvailA decimal(19,6),@Err int=0,@Msg nvarchar(400),@NegErr int=0;
SELECT TOP(1) @Site=SiteCode FROM dbo.FVN_SlotLot WHERE SlotId=@SlotId AND ISNULL(PhieuStatus,0)=0 AND Quantity>0;
IF @Site IS NULL THROW 68970,N'Slot không có dòng PhieuStatus=0 để làm mẫu; đổi @SlotId.',1;
SELECT @Cols=STUFF((SELECT N','+QUOTENAME(name) FROM sys.columns WHERE object_id=OBJECT_ID(N'dbo.FVN_SlotLot') AND is_identity=0 AND is_computed=0
        AND TYPE_NAME(system_type_id)<>N'timestamp' ORDER BY column_id FOR XML PATH(N'')),1,1,N''),
       @Sel=STUFF((SELECT N','+CASE name WHEN N'PhieuStatus' THEN N'3' ELSE QUOTENAME(name) END FROM sys.columns WHERE object_id=OBJECT_ID(N'dbo.FVN_SlotLot')
        AND is_identity=0 AND is_computed=0 AND TYPE_NAME(system_type_id)<>N'timestamp' ORDER BY column_id FOR XML PATH(N'')),1,1,N'');
BEGIN TRANSACTION;
BEGIN TRY
    SET @Sql=N'INSERT dbo.FVN_SlotLot('+@Cols+N') SELECT TOP(1) '+@Sel+N' FROM dbo.FVN_SlotLot WHERE SiteCode=@s AND SlotId=@i AND ISNULL(PhieuStatus,0)=0 AND Quantity>0;';
    EXEC sys.sp_executesql @Sql,N'@s nvarchar(30),@i int',@s=@Site,@i=@SlotId;
    SELECT @Before=SUM(CASE WHEN PhieuStatus=3 THEN 1 ELSE 0 END),@AvailB=SUM(CASE WHEN ISNULL(PhieuStatus,0)=0 THEN Quantity ELSE 0 END)
    FROM dbo.FVN_SlotLot WHERE SiteCode=@Site AND SlotId=@SlotId;
    DECLARE @Lots dbo.FVN_SlotLotTableType;
    INSERT @Lots(ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu)
    SELECT ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu FROM dbo.FVN_SlotLot
    WHERE SiteCode=@Site AND SlotId=@SlotId AND ISNULL(PhieuStatus,0)=0;
    EXEC dbo.usp_FVN_Slot_SaveLots @SiteCode=@Site,@SlotId=@SlotId,@Lots=@Lots;
    SELECT @After=SUM(CASE WHEN PhieuStatus=3 THEN 1 ELSE 0 END),@AvailA=SUM(CASE WHEN ISNULL(PhieuStatus,0)=0 THEN Quantity ELSE 0 END)
    FROM dbo.FVN_SlotLot WHERE SiteCode=@Site AND SlotId=@SlotId;
    /* ca âm: lệch tồn phải bị chặn */
    UPDATE TOP(1) @Lots SET Quantity=Quantity+1;
    BEGIN TRY
        EXEC dbo.usp_FVN_Slot_SaveLots @SiteCode=@Site,@SlotId=@SlotId,@Lots=@Lots;
    END TRY
    BEGIN CATCH SET @NegErr=ERROR_NUMBER(); END CATCH;
END TRY
BEGIN CATCH SET @Err=ERROR_NUMBER(); SET @Msg=LEFT(ERROR_MESSAGE(),400); END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
SELECT @Err AS Loi,@Msg AS ThongBao,@Before AS CachLyTruoc,@After AS CachLySau,@AvailB AS KhaDungTruoc,@AvailA AS KhaDungSau,
       CASE WHEN @Err=0 AND @Before=@After AND @AvailB=@AvailA THEN 'PASS' ELSE 'FAIL' END AS GiuPhieuStatus,
       @NegErr AS LoiCaAm,CASE WHEN @NegErr=51917 THEN 'PASS' ELSE 'FAIL' END AS ChanLech;
GO
