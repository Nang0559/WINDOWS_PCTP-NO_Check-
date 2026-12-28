/* 421 (M-02) - Legacy delivery write fence fail-closed. Chạy lại được. CHƯA CHẠY: thử trên bản sao. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68520,N'Migration 421 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='147') THROW 68521,N'Cần migration 147.',1;
BEGIN TRY
BEGIN TRANSACTION;
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence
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
END;');
EXEC(N'ALTER TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence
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
END;');
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DocQrCode_SessionWriteFence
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
END;');
EXEC(N'ALTER TRIGGER dbo.tr_FVN_DocQrCodeDb_SessionWriteFence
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
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='421')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('421',N'Legacy delivery write fence fail-closed');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
