/* 91 - Ca 1: trim sau xác nhận (H-02). Chạy đúng text proc đang cài, trên bảng shadow trong FVN_T; mọi thứ ROLLBACK.
   Cần quyền CREATE SCHEMA/TABLE/PROC. CHỈ bản sao. */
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
IF OBJECT_ID('tempdb..#FvnSeed') IS NOT NULL DROP PROCEDURE #FvnSeed;
GO
/* INSERT vào bảng shadow FVN_T: cột được truyền + tự điền giá trị giả cho các cột NOT NULL còn lại */
CREATE PROCEDURE #FvnSeed @Table sysname,@Cols nvarchar(max),@Vals nvarchar(max) AS
BEGIN
    DECLARE @Obj int=OBJECT_ID(N'FVN_T.'+@Table),@Extra nvarchar(max),@ExtraV nvarchar(max),@Sql nvarchar(max);
    IF @Obj IS NULL THROW 68960,N'Thiếu bảng shadow.',1;
    SELECT @Extra=(SELECT N','+QUOTENAME(c.name) FROM sys.columns c
                   WHERE c.object_id=@Obj AND c.is_nullable=0 AND c.is_identity=0 AND c.is_computed=0 AND TYPE_NAME(c.system_type_id)<>N'timestamp'
                     AND CHARINDEX(N','+c.name+N',',N','+@Cols+N',')=0 ORDER BY c.column_id FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),
           @ExtraV=(SELECT N','+CASE WHEN TYPE_NAME(c.system_type_id) IN(N'uniqueidentifier') THEN N'NEWID()'
                                     WHEN TYPE_NAME(c.system_type_id) IN(N'date',N'datetime',N'datetime2',N'smalldatetime',N'datetimeoffset',N'time') THEN N'''20260101'''
                                     WHEN TYPE_NAME(c.system_type_id) IN(N'binary',N'varbinary') THEN N'0x00'
                                     WHEN TYPE_NAME(c.system_type_id) IN(N'char',N'nchar',N'varchar',N'nvarchar',N'xml') THEN N'N''0'''
                                     ELSE N'0' END
                   FROM sys.columns c
                   WHERE c.object_id=@Obj AND c.is_nullable=0 AND c.is_identity=0 AND c.is_computed=0 AND TYPE_NAME(c.system_type_id)<>N'timestamp'
                     AND CHARINDEX(N','+c.name+N',',N','+@Cols+N',')=0 ORDER BY c.column_id FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)');
    SET @Sql=N'INSERT FVN_T.'+QUOTENAME(@Table)+N'('+@Cols+ISNULL(@Extra,N'')+N') VALUES('+@Vals+ISNULL(@ExtraV,N'')+N');';
    IF EXISTS(SELECT 1 FROM sys.identity_columns i WHERE i.object_id=@Obj AND CHARINDEX(N','+i.name+N',',N','+@Cols+N',')>0)
        SET @Sql=N'SET IDENTITY_INSERT FVN_T.'+QUOTENAME(@Table)+N' ON;'+@Sql+N'SET IDENTITY_INSERT FVN_T.'+QUOTENAME(@Table)+N' OFF;';
    EXEC sys.sp_executesql @Sql;
END;
GO
EXEC #FvnGuard;
IF ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TEST_COPY')),0)<>1
    THROW 68950,N'Chỉ chạy trên bản sao: EXEC sys.sp_set_session_context N''FVN_TEST_COPY'',1;',1;
IF @@TRANCOUNT<>0 THROW 68951,N'Đóng transaction đang mở trước.',1;
DECLARE @R TABLE(Ca nvarchar(100),MongDoi int,ThucTe int,TrangThai nvarchar(200),KetQua varchar(4));
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery'));
SET @Def=REPLACE(REPLACE(REPLACE(@Def,N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'FVN_T.usp_Trim'),N'MES.FVN_',N'FVN_T.FVN_'),N'dbo.FVN_',N'FVN_T.FVN_');
/* định nghĩa sau ALTER vẫn được lưu dạng CREATE; nếu không thì đổi lại */
IF CHARINDEX(N'CREATE PROC',@Def)=0 SET @Def=REPLACE(@Def,N'ALTER PROC',N'CREATE PROC');
DECLARE @Err int,@State nvarchar(200);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryTransaction',N'SiteCode,PartNo,MaterialLotId,FromSlotId,Quantity,ReferenceType,ReferenceNo,MovementType',N'N''T'',N''P'',10,1,4,''DELIVERY'',N''11111111-1111-1111-1111-111111111111'',''ISSUE''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',16,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',10,10,N''QR-A'',''20260101'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'2,N''T'',1,N''P'',N''L1'',10,10,N''QR-B'',''20260102'',0';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.1 happy: trừ dòng đã quét trước',0,@Err,@State,CASE WHEN @Err=0 AND @State=N'1=10;2=6;' THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryTransaction',N'SiteCode,PartNo,MaterialLotId,FromSlotId,Quantity,ReferenceType,ReferenceNo,MovementType',N'N''T'',N''P'',10,1,4,''DELIVERY'',N''11111111-1111-1111-1111-111111111111'',''ISSUE''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',16,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',10,10,N''QR-A'',''20260101'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'2,N''T'',1,N''P'',N''L1'',10,6,N''QR-B'',''20260102'',0';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.2 C# đã pick trước: giữ nguyên',0,@Err,@State,CASE WHEN @Err=0 AND @State=N'1=10;2=6;' THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',16,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',10,10,N''QR-A'',''20260101'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'2,N''T'',1,N''P'',N''L1'',10,10,N''QR-B'',''20260102'',0';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.3 thiếu ISSUE theo Slot',68450,@Err,@State,CASE WHEN @Err=68450 THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryTransaction',N'SiteCode,PartNo,MaterialLotId,FromSlotId,Quantity,ReferenceType,ReferenceNo,MovementType',N'N''T'',N''P'',10,1,4,''DELIVERY'',N''11111111-1111-1111-1111-111111111111'',''ISSUE''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',16,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',NULL,10,N''QR-A'',''20260101'',0';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.4 SlotLot thiếu MaterialLotId',68452,@Err,@State,CASE WHEN @Err=68452 THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryTransaction',N'SiteCode,PartNo,MaterialLotId,FromSlotId,Quantity,ReferenceType,ReferenceNo,MovementType',N'N''T'',N''P'',10,1,4,''DELIVERY'',N''11111111-1111-1111-1111-111111111111'',''ISSUE''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',16,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',10,10,N''QR-A'',''20260101'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'2,N''T'',1,N''P'',N''L1'',10,10,N''QR-B'',''20260102'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'3,N''T'',1,N''P'',N''L1'',10,1,N''QR-C'',''20260103'',1';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.5 PhieuStatus lạ',68453,@Err,@State,CASE WHEN @Err=68453 THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @State=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_SlotLot FROM dbo.FVN_SlotLot;
    SELECT TOP(0) * INTO FVN_T.FVN_SlotMesLocation FROM dbo.FVN_SlotMesLocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryTransaction FROM MES.FVN_InventoryTransaction;
    SELECT TOP(0) * INTO FVN_T.FVN_InventoryBalance FROM MES.FVN_InventoryBalance;
    SELECT TOP(0) * INTO FVN_T.FVN_MaterialLot FROM MES.FVN_MaterialLot;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_MaterialLot',N'MaterialLotId,SiteCode,PartNo,LotNo',N'10,N''T'',N''P'',N''L1''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''QR-B''';
        EXEC #FvnSeed N'FVN_DeliveryAllocation',N'DeliverySessionId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus',N'''11111111-1111-1111-1111-111111111111'',1,N''T'',N''P'',10,N''LOC'',''FG'',1,4,''POSTED''';
        EXEC #FvnSeed N'FVN_InventoryTransaction',N'SiteCode,PartNo,MaterialLotId,FromSlotId,Quantity,ReferenceType,ReferenceNo,MovementType',N'N''T'',N''P'',10,1,4,''DELIVERY'',N''11111111-1111-1111-1111-111111111111'',''ISSUE''';
        EXEC #FvnSeed N'FVN_InventoryBalance',N'SiteCode,PartNo,MaterialLotId,SlotId,LocationNo,StockState,OnHandQty,ReservedQty',N'N''T'',N''P'',10,1,N''LOC'',''FG'',10,0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'1,N''T'',1,N''P'',N''L1'',10,10,N''QR-A'',''20260101'',0';
        EXEC #FvnSeed N'FVN_SlotLot',N'SlotLotId,SiteCode,SlotId,ItemCode,LotNo,MaterialLotId,Quantity,QrData,ImportDate,PhieuStatus',N'2,N''T'',1,N''P'',N''L1'',10,10,N''QR-B'',''20260102'',0';
        EXEC FVN_T.usp_Trim @DeliverySessionId='11111111-1111-1111-1111-111111111111';
    SELECT @State=(SELECT CONCAT(SlotLotId,N'=',Quantity,N';') FROM FVN_T.FVN_SlotLot ORDER BY SlotLotId FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(200)');
END TRY
BEGIN CATCH
    SET @Err=ERROR_NUMBER(); SET @State=LEFT(ERROR_MESSAGE(),200);
END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'1.6 lệch có sẵn: không fail-open',68454,@Err,@State,CASE WHEN @Err=68454 THEN 'PASS' ELSE 'FAIL' END);

SELECT * FROM @R;
SELECT CASE WHEN SCHEMA_ID(N'FVN_T') IS NULL AND @@TRANCOUNT=0 THEN 'ROLLBACK SACH' ELSE 'CON SOT' END AS DonDep;
GO
