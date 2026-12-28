/* Rollback 421: trả về bản trong migration gốc. CẢNH BÁO: mở lại lỗ fail-open mà 421 đã đóng. */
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='421') THROW 68931,N'421 không có trong ledger (đã rollback?).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('422','430','431','432','433')) THROW 68930,N'Rollback migration mới hơn trước.',1;
BEGIN TRANSACTION;
EXEC #FvnExpect N'dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence',N'ALTER TRIGGER dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence
ON dbo.FVN_DeliveryTmpLine
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    /* M-02 fail-closed */
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''FVN_DeliveryTmpLine mutation'';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT r.SiteCode,r.CustomerNo,CONVERT(date,r.NGAYGIAO),m.Mode
        FROM (SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM inserted
              UNION SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM deleted) r
        CROSS APPLY(VALUES(''MP''),(''SP'')) m(Mode)
        WHERE r.SiteCode IS NOT NULL AND r.CustomerNo IS NOT NULL AND r.NGAYGIAO IS NOT NULL
          AND (m.Mode=CASE WHEN r.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END OR ISNULL(r.DeliveryKind,'''') NOT IN(''NORMAL'',''SP'',''DB'',''CUSTOMER''));
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;';
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence
ON dbo.FVN_DeliveryTmpLine
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128);
    SET @Operation=CASE WHEN EXISTS(SELECT 1 FROM inserted) AND EXISTS(SELECT 1 FROM deleted)
                        THEN N''FVN_DeliveryTmpLine UPDATE''
                        WHEN EXISTS(SELECT 1 FROM inserted) THEN N''FVN_DeliveryTmpLine INSERT''
                        ELSE N''FVN_DeliveryTmpLine DELETE'' END;

    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT ScopeRows.SiteCode,ScopeRows.CustomerNo,
               CONVERT(date,ScopeRows.NGAYGIAO),
               CASE WHEN ScopeRows.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM
        (
            SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM inserted
            UNION
            SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM deleted
        ) ScopeRows
        WHERE ScopeRows.SiteCode IS NOT NULL
          AND ScopeRows.CustomerNo IS NOT NULL
          AND ScopeRows.NGAYGIAO IS NOT NULL
          AND ScopeRows.DeliveryKind IN(''NORMAL'',''SP'',''DB'',''CUSTOMER'');

    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;');
EXEC #FvnExpect N'dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence',N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence
ON dbo.FVN_LUUPHIEUGIAOHANG
AFTER INSERT
AS
BEGIN
    /* M-02 fail-closed */
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''usp_FVN_Delivery_ConfirmStock / legacy delivery insert'';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        /* Không khớp dòng tạm: vẫn chặn theo ngày của chính phiếu, cả MP và SP. */
        SELECT DISTINCT i.SiteCode,i.CustomerCode,CONVERT(date,i.NGAYGIAO),m.Mode
        FROM inserted i
        LEFT JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=i.SiteCode AND l.CustomerNo=i.CustomerCode AND l.STT=i.STT
         AND CONVERT(date,l.NGAYGIAO)=CONVERT(date,i.NGAYGIAO)
        CROSS APPLY(VALUES(''MP''),(''SP'')) m(Mode)
        WHERE i.SiteCode IS NOT NULL AND i.CustomerCode IS NOT NULL AND i.NGAYGIAO IS NOT NULL
          AND (m.Mode=CASE WHEN l.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END OR ISNULL(l.DeliveryKind,'''') NOT IN(''NORMAL'',''SP'',''DB'',''CUSTOMER''));
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;';
EXEC(N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence
ON dbo.FVN_LUUPHIEUGIAOHANG
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''usp_FVN_Delivery_ConfirmStock / legacy delivery insert'';

    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.SiteCode,l.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN l.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM inserted i
        INNER JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=i.SiteCode
         AND l.CustomerNo=i.CustomerCode
         AND l.STT=i.STT
         AND CONVERT(date,l.NGAYGIAO)=CONVERT(date,i.NGAYGIAO)
        WHERE i.SiteCode IS NOT NULL AND i.CustomerCode IS NOT NULL
          AND i.NGAYGIAO IS NOT NULL
          AND l.DeliveryKind IN(''NORMAL'',''SP'',''DB'',''CUSTOMER'');

    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;');
EXEC #FvnExpect N'dbo.tr_FVN_DocQrCode_SessionWriteFence',N'ALTER TRIGGER dbo.tr_FVN_DocQrCode_SessionWriteFence
ON dbo.FVN_DocQrCode
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    /* M-02 fail-closed */
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''legacy DOCQRCODE MAIN mutation'';
    /* Không có dòng tạm nào để xác định ngày: chặn nếu khách đang có phiên đã quét/giữ, bất kể ngày. */
    IF EXISTS(SELECT 1 FROM inserted q
        JOIN MES.FVN_DeliverySession s ON s.SiteCode=q.SiteCode AND s.CustomerNo=q.CustomerNo
             AND s.DeliveryMode=CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END AND s.SessionStatus IN(''OPEN'',''PREPARING'')
        WHERE NOT EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine l WHERE l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo
                         AND l.DeliveryKind=q.DeliveryKind AND l.NGAYGIAO IS NOT NULL)
          AND (EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan c WHERE c.DeliverySessionId=s.DeliverySessionId)
               OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliverySessionId=s.DeliverySessionId AND a.AllocationStatus=''ALLOCATED'')))
        THROW 58614,N''Không xác định được ngày giao của tem, trong khi có phiên MES đang quét/giữ.'',1;
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        /* Tem chưa có mã khách (FCC chờ ghép) hoặc mã không khớp: dùng mọi ngày của phiếu đang nạp. */
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM (SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM inserted
              UNION SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM deleted) q
        JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo AND l.DeliveryKind=q.DeliveryKind
         AND (l.MAHANG=q.MAHANGHVN
              OR NOT EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine x WHERE x.SiteCode=q.SiteCode AND x.CustomerNo=q.CustomerNo
                            AND x.DeliveryKind=q.DeliveryKind AND x.MAHANG=q.MAHANGHVN))
        WHERE q.SiteCode IS NOT NULL AND q.CustomerNo IS NOT NULL AND l.NGAYGIAO IS NOT NULL;
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;';
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DocQrCode_SessionWriteFence
ON dbo.FVN_DocQrCode
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''legacy DOCQRCODE MAIN mutation'';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM
        (
            SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM inserted
            UNION
            SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM deleted
        ) q
        INNER JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo
         AND l.DeliveryKind=q.DeliveryKind AND l.MAHANG=q.MAHANGHVN
        WHERE q.SiteCode IS NOT NULL AND q.CustomerNo IS NOT NULL
          AND l.NGAYGIAO IS NOT NULL AND q.DeliveryKind IN(''NORMAL'',''SP'',''DB'',''CUSTOMER'');
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;');
EXEC #FvnExpect N'dbo.tr_FVN_DocQrCodeDb_SessionWriteFence',N'ALTER TRIGGER dbo.tr_FVN_DocQrCodeDb_SessionWriteFence
ON dbo.FVN_DocQrCodeDb
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    /* M-02 fail-closed */
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''legacy DOCQRCODE DB mutation'';
    /* Không có dòng tạm nào để xác định ngày: chặn nếu khách đang có phiên đã quét/giữ, bất kể ngày. */
    IF EXISTS(SELECT 1 FROM inserted q
        JOIN MES.FVN_DeliverySession s ON s.SiteCode=q.SiteCode AND s.CustomerNo=q.CustomerNo
             AND s.DeliveryMode=CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END AND s.SessionStatus IN(''OPEN'',''PREPARING'')
        WHERE NOT EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine l WHERE l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo
                         AND l.DeliveryKind=q.DeliveryKind AND l.NGAYGIAO IS NOT NULL)
          AND (EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan c WHERE c.DeliverySessionId=s.DeliverySessionId)
               OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliverySessionId=s.DeliverySessionId AND a.AllocationStatus=''ALLOCATED'')))
        THROW 58614,N''Không xác định được ngày giao của tem, trong khi có phiên MES đang quét/giữ.'',1;
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        /* Tem chưa có mã khách (FCC chờ ghép) hoặc mã không khớp: dùng mọi ngày của phiếu đang nạp. */
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM (SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM inserted
              UNION SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM deleted) q
        JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo AND l.DeliveryKind=q.DeliveryKind
         AND (l.MAHANG=q.MAHANGHVN
              OR NOT EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine x WHERE x.SiteCode=q.SiteCode AND x.CustomerNo=q.CustomerNo
                            AND x.DeliveryKind=q.DeliveryKind AND x.MAHANG=q.MAHANGHVN))
        WHERE q.SiteCode IS NOT NULL AND q.CustomerNo IS NOT NULL AND l.NGAYGIAO IS NOT NULL;
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;';
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DocQrCodeDb_SessionWriteFence
ON dbo.FVN_DocQrCodeDb
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N''legacy DOCQRCODE DB mutation'';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind=''SP'' THEN ''SP'' ELSE ''MP'' END
        FROM
        (
            SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM inserted
            UNION
            SELECT SiteCode,CustomerNo,DeliveryKind,MAHANGHVN FROM deleted
        ) q
        INNER JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.CustomerNo=q.CustomerNo
         AND l.DeliveryKind=q.DeliveryKind AND l.MAHANG=q.MAHANGHVN
        WHERE q.SiteCode IS NOT NULL AND q.CustomerNo IS NOT NULL
          AND l.NGAYGIAO IS NOT NULL AND q.DeliveryKind IN(''NORMAL'',''SP'',''DB'',''CUSTOMER'');
    OPEN ScopeCursor;
    FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_Delivery_DemandNoActiveSession
            @SiteCode=@SiteCode,@CustomerNo=@CustomerNo,@SessionDate=@SessionDate,
            @DeliveryMode=@DeliveryMode,@Operation=@Operation;
        FETCH NEXT FROM ScopeCursor INTO @SiteCode,@CustomerNo,@SessionDate,@DeliveryMode;
    END;
    CLOSE ScopeCursor;
    DEALLOCATE ScopeCursor;
END;');
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='421';
COMMIT TRANSACTION;
PRINT N'Rollback 421 OK';
GO
