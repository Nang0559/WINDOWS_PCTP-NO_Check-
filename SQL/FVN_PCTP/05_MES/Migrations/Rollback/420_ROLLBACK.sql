/* Rollback 420: trả về bản trong migration gốc. CẢNH BÁO: mở lại lỗ fail-open mà 420 đã đóng. */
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='420') THROW 68931,N'420 không có trong ledger (đã rollback?).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('421','422','430','431','432','433')) THROW 68930,N'Rollback migration mới hơn trước.',1;
BEGIN TRANSACTION;
EXEC #FvnExpect N'MES.vw_FVN_DeliveryLineLegacyShipped',N'ALTER VIEW MES.vw_FVN_DeliveryLineLegacyShipped AS
SELECT s.DeliverySessionId,s.SessionStatus,l.DeliverySessionLineId,l.ShippedQty,h.SiteCode,h.DeliveryRowId
FROM MES.FVN_DeliverySession s
JOIN MES.FVN_DeliverySessionLine l ON l.DeliverySessionId=s.DeliverySessionId
CROSS APPLY (SELECT MAX(CASE WHEN k=N''CUA'' THEN v END) Cua,MAX(CASE WHEN k=N''TRUYEN'' THEN v END) Truyen,
                    MAX(CASE WHEN k=N''PONO'' THEN v END) PoNo,MAX(CASE WHEN k=N''POITEM'' THEN v END) PoItem
  FROM (SELECT UPPER(REPLACE(REPLACE([key],N''_'',N''''),N''-'',N'''')) k,LTRIM(RTRIM(CONVERT(nvarchar(400),[value]))) v
        FROM OPENJSON(CASE WHEN ISJSON(l.SourcePayload)=1 THEN l.SourcePayload ELSE N''{}'' END)) j) p
JOIN dbo.FVN_LUUPHIEUGIAOHANG h
  ON h.SiteCode=s.SiteCode AND h.CustomerCode=s.CustomerNo AND CONVERT(date,h.NGAYGIAO)=s.SessionDate
 AND h.MAHANG=l.CustomerPartNo AND h.[STATUS]=N''OK''
 AND (p.Cua IS NULL OR LTRIM(RTRIM(ISNULL(h.CUA,N'''')))=p.Cua)
 AND (p.Truyen IS NULL OR LTRIM(RTRIM(ISNULL(h.TRUYEN,N'''')))=p.Truyen)
 AND (ISNULL(p.PoNo,N'''')=N'''' OR ISNULL(h.PO_NO,N'''')=N'''' OR LTRIM(RTRIM(h.PO_NO))=p.PoNo)
 AND (ISNULL(p.PoItem,N'''')=N'''' OR ISNULL(h.PO_ITEM,N'''')=N'''' OR LTRIM(RTRIM(h.PO_ITEM))=p.PoItem)
CROSS APPLY (SELECT TRY_CONVERT(int,NULLIF(REPLACE(REPLACE(REPLACE(COALESCE(NULLIF(h.GIOGIAOFCC,N''''),h.GIOGIAO),
    N''H'',N''''),N'''''''',N''''),N'' '',N''''),N'''')) Gio,
  N'',''+REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(s.DeliveryHour,N'''''''',N''''),N''H'',N''''),N''('',N''''),N'')'',N''''),N''+'',N'',''),N'' '',N'''')+N'','' Gios) g
WHERE NULLIF(s.DeliveryHour,N'''') IS NULL OR g.Gio IS NULL
   OR g.Gios LIKE N''%[^0-9,]%''
   OR g.Gios LIKE N''%,''+CONVERT(nvarchar(11),g.Gio)+N'',%''
   OR g.Gios LIKE N''%,0''+CONVERT(nvarchar(11),g.Gio)+N'',%'';';
EXEC(N'ALTER VIEW MES.vw_FVN_DeliveryLineLegacyShipped AS
SELECT s.DeliverySessionId,s.SessionStatus,l.DeliverySessionLineId,l.ShippedQty,h.SiteCode,h.DeliveryRowId
FROM MES.FVN_DeliverySession s
JOIN MES.FVN_DeliverySessionLine l ON l.DeliverySessionId=s.DeliverySessionId
CROSS APPLY (SELECT MAX(CASE WHEN k=N''CUA'' THEN v END) Cua,MAX(CASE WHEN k=N''TRUYEN'' THEN v END) Truyen,
                    MAX(CASE WHEN k=N''PONO'' THEN v END) PoNo,MAX(CASE WHEN k=N''POITEM'' THEN v END) PoItem
  FROM (SELECT UPPER(REPLACE(REPLACE([key],N''_'',N''''),N''-'',N'''')) k,LTRIM(RTRIM(CONVERT(nvarchar(400),[value]))) v
        FROM OPENJSON(CASE WHEN ISJSON(l.SourcePayload)=1 THEN l.SourcePayload ELSE N''{}'' END)) j) p
JOIN dbo.FVN_LUUPHIEUGIAOHANG h
  ON h.SiteCode=s.SiteCode AND h.CustomerCode=s.CustomerNo AND CONVERT(date,h.NGAYGIAO)=s.SessionDate
 AND h.MAHANG=l.CustomerPartNo AND h.[STATUS]=N''OK''
 AND LTRIM(RTRIM(ISNULL(h.CUA,N'''')))=ISNULL(p.Cua,N'''')
 AND LTRIM(RTRIM(ISNULL(h.TRUYEN,N'''')))=ISNULL(p.Truyen,N'''')
 AND (ISNULL(p.PoNo,N'''')=N'''' OR ISNULL(h.PO_NO,N'''')=N'''' OR LTRIM(RTRIM(h.PO_NO))=p.PoNo)
 AND (ISNULL(p.PoItem,N'''')=N'''' OR ISNULL(h.PO_ITEM,N'''')=N'''' OR LTRIM(RTRIM(h.PO_ITEM))=p.PoItem)
CROSS APPLY (SELECT TRY_CONVERT(int,NULLIF(REPLACE(REPLACE(REPLACE(COALESCE(NULLIF(h.GIOGIAOFCC,N''''),h.GIOGIAO),
    N''H'',N''''),N'''''''',N''''),N'' '',N''''),N'''')) Gio,
  N'',''+REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(s.DeliveryHour,N'''''''',N''''),N''H'',N''''),N''('',N''''),N'')'',N''''),N''+'',N'',''),N'' '',N'''')+N'','' Gios) g
WHERE NULLIF(s.DeliveryHour,N'''') IS NULL OR g.Gio IS NULL
   OR g.Gios LIKE N''%,''+CONVERT(nvarchar(11),g.Gio)+N'',%''
   OR g.Gios LIKE N''%,0''+CONVERT(nvarchar(11),g.Gio)+N'',%'';');
EXEC #FvnExpect N'dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard',N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard
ON dbo.FVN_LUUPHIEUGIAOHANG AFTER INSERT, UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM deleted) AND NOT UPDATE([STATUS]) RETURN;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.SiteCode=x.SiteCode AND v.DeliveryRowId=x.DeliveryRowId
   WHERE NOT EXISTS(SELECT 1 FROM deleted o WHERE o.DeliveryRowId=x.DeliveryRowId AND o.[STATUS]=N''OK'')
     AND v.SessionStatus IN(''CONFIRMED'',''CLOSED'') AND v.ShippedQty>0)
  THROW 68434,N''Đơn đã giao qua MES Delivery Session đã CONFIRMED, không được ConfirmStock lại.'',1;
END;';
EXEC(N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard
ON dbo.FVN_LUUPHIEUGIAOHANG AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.SiteCode=x.SiteCode AND v.DeliveryRowId=x.DeliveryRowId
   WHERE v.SessionStatus IN(''CONFIRMED'',''CLOSED'') AND v.ShippedQty>0)
  THROW 68434,N''Đơn đã giao qua MES Delivery Session đã CONFIRMED, không được ConfirmStock lại.'',1;
END;');
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='420';
COMMIT TRANSACTION;
PRINT N'Rollback 420 OK';
GO
