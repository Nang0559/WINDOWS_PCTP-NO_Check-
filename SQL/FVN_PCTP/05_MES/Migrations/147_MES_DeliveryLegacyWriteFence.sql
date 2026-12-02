/*
 Migration 147: database fence for legacy delivery writes.
 Requires 137 (session), 138 (scan/allocation), and 141 (session confirmation).
 The fence is scoped by Site + Customer + SessionDate + MP/SP and only activates
 while the session is OPEN/PREPARING and has at least one scan or ALLOCATED reservation.
 The temp-line trigger covers legacy updates/deletes/inserts; the delivery-history
 trigger blocks migration 119 before its subsequent stock ISSUE. Both run inside
 the writer transaction, so THROW rolls back all preceding writes in that transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58600,N'Migration 147 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='137')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='138')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='141')
    THROW 58601,N'Migration 147 yêu cầu 137, 138 và 141.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='147')
    RETURN;
IF OBJECT_ID(N'dbo.FVN_DeliveryTmpLine',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DocQrCode',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NULL
    THROW 58602,N'Thiếu bảng legacy delivery/TMP/DOCQR cần đặt write fence (bao gồm DOCQRCODE_DB).',1;
GO

IF OBJECT_ID(N'MES.usp_FVN_Delivery_DemandNoActiveSession',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_DemandNoActiveSession AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_DemandNoActiveSession
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @SessionDate date,
    @DeliveryMode varchar(20),
    @Operation nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @@TRANCOUNT=0
        THROW 58610,N'Legacy delivery write fence must execute inside the writer transaction.',1;
    IF @DeliveryMode NOT IN('MP','SP') OR @SessionDate IS NULL
        THROW 58611,N'Legacy delivery write fence received invalid scope.',1;

    DECLARE @LockResult int,
            @Resource nvarchar(255)=N'FVN_DLV_SESSION_WRITE:'+@SiteCode+N':'+@CustomerNo+N':'
                +CONVERT(nvarchar(10),@SessionDate,120)+N':'+@DeliveryMode;

    EXEC @LockResult=sys.sp_getapplock
        @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
    IF @LockResult<0
        THROW 58612,N'Could not acquire the delivery-session write fence.',1;

    IF EXISTS
    (
        SELECT 1
        FROM MES.FVN_DeliverySession s WITH(UPDLOCK,HOLDLOCK)
        WHERE s.SiteCode=@SiteCode
          AND s.CustomerNo=@CustomerNo
          AND s.SessionDate=@SessionDate
          AND s.DeliveryMode=@DeliveryMode
          AND s.SessionStatus IN('OPEN','PREPARING')
          AND
          (
              EXISTS
              (
                  SELECT 1 FROM MES.FVN_DeliveryScan sc WITH(UPDLOCK,HOLDLOCK)
                  WHERE sc.DeliverySessionId=s.DeliverySessionId
              )
              OR EXISTS
              (
                  SELECT 1 FROM MES.FVN_DeliveryAllocation a WITH(UPDLOCK,HOLDLOCK)
                  WHERE a.DeliverySessionId=s.DeliverySessionId
                    AND a.AllocationStatus='ALLOCATED'
              )
          )
    )
    BEGIN
        DECLARE @Message nvarchar(2048)=N'Legacy write bị chặn ('+ISNULL(@Operation,N'?')
            +N'): tồn tại MES Delivery Session OPEN/PREPARING đã scan hoặc reserve cho cùng Site/Customer/ngày/MP-SP. '
            +N'Hãy tiếp tục hoặc đóng session trên MES Delivery Session.';
        THROW 58613,@Message,1;
    END;
END;
GO

/* The temp line is the legacy write boundary used by QR/confirm flows.
   Check both inserted and deleted scopes so replacement/clear operations are fenced too. */
IF OBJECT_ID(N'dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence',N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence;
GO
CREATE TRIGGER dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence
ON dbo.FVN_DeliveryTmpLine
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128);
    SET @Operation=CASE WHEN EXISTS(SELECT 1 FROM inserted) AND EXISTS(SELECT 1 FROM deleted)
                        THEN N'FVN_DeliveryTmpLine UPDATE'
                        WHEN EXISTS(SELECT 1 FROM inserted) THEN N'FVN_DeliveryTmpLine INSERT'
                        ELSE N'FVN_DeliveryTmpLine DELETE' END;

    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT ScopeRows.SiteCode,ScopeRows.CustomerNo,
               CONVERT(date,ScopeRows.NGAYGIAO),
               CASE WHEN ScopeRows.DeliveryKind='SP' THEN 'SP' ELSE 'MP' END
        FROM
        (
            SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM inserted
            UNION
            SELECT SiteCode,CustomerNo,DeliveryKind,NGAYGIAO FROM deleted
        ) ScopeRows
        WHERE ScopeRows.SiteCode IS NOT NULL
          AND ScopeRows.CustomerNo IS NOT NULL
          AND ScopeRows.NGAYGIAO IS NOT NULL
          AND ScopeRows.DeliveryKind IN('NORMAL','SP','DB','CUSTOMER');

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
END;
GO

/* Migration 119 inserts delivery history before posting ISSUE. Match that insert
   back to its staging row, then fence before the stock movement starts. */
IF OBJECT_ID(N'dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence',N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence;
GO
CREATE TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionWriteFence
ON dbo.FVN_LUUPHIEUGIAOHANG
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N'usp_FVN_Delivery_ConfirmStock / legacy delivery insert';

    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.SiteCode,l.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN l.DeliveryKind='SP' THEN 'SP' ELSE 'MP' END
        FROM inserted i
        INNER JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=i.SiteCode
         AND l.CustomerNo=i.CustomerCode
         AND l.STT=i.STT
         AND CONVERT(date,l.NGAYGIAO)=CONVERT(date,i.NGAYGIAO)
        WHERE i.SiteCode IS NOT NULL AND i.CustomerCode IS NOT NULL
          AND i.NGAYGIAO IS NOT NULL
          AND l.DeliveryKind IN('NORMAL','SP','DB','CUSTOMER');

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
END;
GO

/* Legacy QR table mutations are also fenced. Date is resolved through the matching
   customer-part staging line, since the QR rows themselves do not carry SessionDate. */
IF OBJECT_ID(N'dbo.tr_FVN_DocQrCode_SessionWriteFence',N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_DocQrCode_SessionWriteFence;
GO
CREATE TRIGGER dbo.tr_FVN_DocQrCode_SessionWriteFence
ON dbo.FVN_DocQrCode
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N'legacy DOCQRCODE MAIN mutation';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind='SP' THEN 'SP' ELSE 'MP' END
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
          AND l.NGAYGIAO IS NOT NULL AND q.DeliveryKind IN('NORMAL','SP','DB','CUSTOMER');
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
END;
GO

IF OBJECT_ID(N'dbo.tr_FVN_DocQrCodeDb_SessionWriteFence',N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_DocQrCodeDb_SessionWriteFence;
GO
CREATE TRIGGER dbo.tr_FVN_DocQrCodeDb_SessionWriteFence
ON dbo.FVN_DocQrCodeDb
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@SessionDate date,
            @DeliveryMode varchar(20),@Operation nvarchar(128)=N'legacy DOCQRCODE DB mutation';
    DECLARE ScopeCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT q.SiteCode,q.CustomerNo,CONVERT(date,l.NGAYGIAO),
               CASE WHEN q.DeliveryKind='SP' THEN 'SP' ELSE 'MP' END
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
          AND l.NGAYGIAO IS NOT NULL AND q.DeliveryKind IN('NORMAL','SP','DB','CUSTOMER');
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
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='147')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('147',N'Database fence blocks legacy delivery writers for active scanned/reserved MES sessions');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='147';
GO
