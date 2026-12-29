/* 420 (M-01) - Delivery gap guard: missing payload, odd hour, status update. Chạy lại được. CHƯA CHẠY: thử trên bản sao. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68510,N'Migration 420 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413A') THROW 68511,N'Cần migration 413A.',1;
BEGIN TRY
BEGIN TRANSACTION;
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
   OR g.Gios LIKE N''%,0''+CONVERT(nvarchar(11),g.Gio)+N'',%'';');
EXEC(N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard
ON dbo.FVN_LUUPHIEUGIAOHANG AFTER INSERT, UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM deleted) AND NOT UPDATE([STATUS]) RETURN;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.vw_FVN_DeliveryLineLegacyShipped v WITH(HOLDLOCK) ON v.SiteCode=x.SiteCode AND v.DeliveryRowId=x.DeliveryRowId
   WHERE NOT EXISTS(SELECT 1 FROM deleted o WHERE o.DeliveryRowId=x.DeliveryRowId AND o.[STATUS]=N''OK'')
     AND v.SessionStatus IN(''CONFIRMED'',''CLOSED'') AND v.ShippedQty>0)
  THROW 68434,N''Đơn đã giao qua MES Delivery Session đã CONFIRMED, không được ConfirmStock lại.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='420')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('420',N'Delivery gap guard: missing payload, odd hour, status update');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
