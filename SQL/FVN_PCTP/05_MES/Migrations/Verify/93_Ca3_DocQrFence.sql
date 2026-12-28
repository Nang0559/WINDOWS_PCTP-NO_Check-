/* 93 - Ca 3: hàng rào DocQrCode (M-02) khi bảng trống dữ liệu VN2W. Trigger thật được dựng lại trên bảng shadow; ROLLBACK. CHỈ bản sao.
   3.2 FAIL trước 432, PASS sau 432. */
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
DECLARE @R TABLE(Ca nvarchar(100),MongDoi int,ThucTe int,ThongBao nvarchar(200),KetQua varchar(4));
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.tr_FVN_DocQrCode_SessionWriteFence'));
SET @Def=REPLACE(REPLACE(REPLACE(@Def,N'dbo.tr_FVN_DocQrCode_SessionWriteFence',N'FVN_T.tr_Fence'),N'MES.FVN_',N'FVN_T.FVN_'),N'dbo.FVN_',N'FVN_T.FVN_');
IF CHARINDEX(N'CREATE TRIGGER',@Def)=0 SET @Def=REPLACE(@Def,N'ALTER TRIGGER',N'CREATE TRIGGER');
DECLARE @Err int,@Msg nvarchar(200);

SET @Err=0; SET @Msg=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_DocQrCode FROM dbo.FVN_DocQrCode;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryTmpLine FROM dbo.FVN_DeliveryTmpLine;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliverySession FROM MES.FVN_DeliverySession;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
        EXEC #FvnSeed N'FVN_DeliverySession',N'DeliverySessionId,SiteCode,CustomerNo,DeliveryMode,SessionStatus',N'''11111111-1111-1111-1111-111111111111'',N''VN2W'',N''TESTCUS'',''MP'',''PREPARING''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''X''';
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_DocQrCode',N'SiteCode,CustomerNo,DeliveryKind,MAHANGHVN',N'N''VN2W'',N''TESTCUS'',''NORMAL'',N''P''';
END TRY
BEGIN CATCH SET @Err=ERROR_NUMBER(); SET @Msg=LEFT(ERROR_MESSAGE(),200); END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'3.1 INSERT, không có dòng tạm, phiên đang quét',58614,@Err,@Msg,CASE WHEN @Err=58614 THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @Msg=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_DocQrCode FROM dbo.FVN_DocQrCode;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryTmpLine FROM dbo.FVN_DeliveryTmpLine;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliverySession FROM MES.FVN_DeliverySession;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
        EXEC #FvnSeed N'FVN_DocQrCode',N'SiteCode,CustomerNo,DeliveryKind,MAHANGHVN',N'N''VN2W'',N''TESTCUS'',''NORMAL'',N''P''';
        EXEC #FvnSeed N'FVN_DeliverySession',N'DeliverySessionId,SiteCode,CustomerNo,DeliveryMode,SessionStatus',N'''11111111-1111-1111-1111-111111111111'',N''VN2W'',N''TESTCUS'',''MP'',''PREPARING''';
        EXEC #FvnSeed N'FVN_DeliveryScan',N'DeliveryScanId,DeliverySessionId,QrPayload',N'1,''11111111-1111-1111-1111-111111111111'',N''X''';
    EXEC sys.sp_executesql @Def;
        DELETE FVN_T.FVN_DocQrCode;
END TRY
BEGIN CATCH SET @Err=ERROR_NUMBER(); SET @Msg=LEFT(ERROR_MESSAGE(),200); END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'3.2 DELETE, không có dòng tạm, phiên đang quét',58614,@Err,@Msg,CASE WHEN @Err=58614 THEN 'PASS' ELSE 'FAIL' END);

SET @Err=0; SET @Msg=NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC(N'CREATE SCHEMA FVN_T AUTHORIZATION dbo;');
    SELECT TOP(0) * INTO FVN_T.FVN_DocQrCode FROM dbo.FVN_DocQrCode;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryTmpLine FROM dbo.FVN_DeliveryTmpLine;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliverySession FROM MES.FVN_DeliverySession;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryScan FROM MES.FVN_DeliveryScan;
    SELECT TOP(0) * INTO FVN_T.FVN_DeliveryAllocation FROM MES.FVN_DeliveryAllocation;
    EXEC sys.sp_executesql @Def;
        EXEC #FvnSeed N'FVN_DocQrCode',N'SiteCode,CustomerNo,DeliveryKind,MAHANGHVN',N'N''VN2W'',N''TESTCUS'',''NORMAL'',N''P''';
END TRY
BEGIN CATCH SET @Err=ERROR_NUMBER(); SET @Msg=LEFT(ERROR_MESSAGE(),200); END CATCH;
IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
INSERT @R VALUES(N'3.3 INSERT, không có phiên',0,@Err,@Msg,CASE WHEN @Err=0 THEN 'PASS' ELSE 'FAIL' END);

SELECT * FROM @R;
SELECT CASE WHEN SCHEMA_ID(N'FVN_T') IS NULL AND @@TRANCOUNT=0 THEN 'ROLLBACK SACH' ELSE 'CON SOT' END AS DonDep;
GO
