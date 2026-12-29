/* 413A - Khóa GAP luồng giao cũ <-> DeliverySession. Fence 147 và SourceLineKey giữ nguyên.
   Khóa đối chiếu (không dùng STT): Site, khách, ngày, mã khách, cửa, truyền, giờ; PO_NO/PO_ITEM khi cả hai bên có. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68428,N'Migration 413A chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='412A')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='412B')
    THROW 68429,N'Cần migrations 412A và 412B trước 413A.',1;
BEGIN TRY
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.vw_FVN_DeliveryLineLegacyShipped',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_DeliveryLineLegacyShipped AS SELECT 1 AS Stub;');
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
IF OBJECT_ID(N'MES.tr_FVN_DeliverySessionLine_LegacyShippedGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_DeliverySessionLine_LegacyShippedGuard ON MES.FVN_DeliverySessionLine AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_DeliverySessionLine_LegacyShippedGuard
ON MES.FVN_DeliverySessionLine AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @m nvarchar(400);
 SELECT TOP(1) @m=N''Mã ''+x.CustomerPartNo+N'' đã xuất ở luồng giao cũ (cùng ngày/giờ/cửa/truyền/PO), không được lập phiên.''
 FROM inserted x
 JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.DeliverySessionLineId=x.DeliverySessionLineId;
 IF @m IS NOT NULL THROW 68430,@m,1;
END;');
IF OBJECT_ID(N'MES.tr_FVN_DeliverySession_ConfirmGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_DeliverySession_ConfirmGuard ON MES.FVN_DeliverySession AFTER UPDATE AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_DeliverySession_ConfirmGuard
ON MES.FVN_DeliverySession AFTER UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted i JOIN deleted d ON d.DeliverySessionId=i.DeliverySessionId
   WHERE d.SessionStatus=''CONFIRMED'' AND i.SessionStatus NOT IN(''CONFIRMED'',''CLOSED''))
  THROW 68431,N''Phiên đã CONFIRMED, không được mở lại hoặc hủy.'',1;
 DECLARE @New TABLE(Id uniqueidentifier PRIMARY KEY);
 INSERT @New SELECT i.DeliverySessionId FROM inserted i JOIN deleted d ON d.DeliverySessionId=i.DeliverySessionId
 WHERE i.SessionStatus=''CONFIRMED'' AND d.SessionStatus<>''CONFIRMED'';
 IF EXISTS(SELECT 1 FROM @New n WHERE
      NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryScan c WHERE c.DeliverySessionId=n.Id AND c.ScanStatus IN(''ALLOCATED'',''POSTED''))
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliverySessionId=n.Id AND a.AllocationStatus=''POSTED''))
  THROW 68432,N''Phiên chưa quét, không được xác nhận.'',1;
 IF EXISTS(SELECT 1 FROM @New n
   JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.DeliverySessionId=n.Id AND v.ShippedQty>0)
  THROW 68433,N''Có dòng đã xuất ở luồng giao cũ, không được xác nhận phiên.'',1;
END;');
IF OBJECT_ID(N'dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard ON dbo.FVN_LUUPHIEUGIAOHANG AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard
ON dbo.FVN_LUUPHIEUGIAOHANG AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.SiteCode=x.SiteCode AND v.DeliveryRowId=x.DeliveryRowId
   WHERE v.SessionStatus IN(''CONFIRMED'',''CLOSED'') AND v.ShippedQty>0)
  THROW 68434,N''Đơn đã giao qua MES Delivery Session đã CONFIRMED, không được ConfirmStock lại.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413A')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('413A',N'Close gap between legacy delivery and delivery session');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
