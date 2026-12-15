/*
 Migration 273: request CORQ chưa xuất xong KHÔNG còn giữ dữ liệu lỗi thời khi dòng đơn đổi sang mã không còn xác định được.
 Trước: import chỉ hủy request khi dòng đơn biến mất / đã giao (orphan). Dòng đơn đổi sang mã NO_RULE / CODE_NOT_FOUND ... vẫn nằm trong
        tập import nên request REQUESTED/PARTIAL cũ vẫn xuất được theo mã, số lượng và slot FG cũ, không ai biết.
 Nay:  mỗi lần import, request REQUESTED/PARTIAL mà dòng đơn ra NO_RULE, CODE_NOT_FOUND, MULTIPLE_STOCK_PART, QTY_CONVERSION,
       INVALID_ROW hoặc FG_DIRECT bị GIỮ: ghi ImportHoldCode / ImportHoldMessage / ImportHoldAtUtc; usp_..._Issue từ chối xuất (62730);
       danh sách request hiện hai cột này; kết quả kiểm tra nối thêm "Yêu cầu CORQ-... đang bị GIỮ" vào cột Thông báo.
       Dòng đơn hợp lệ trở lại (UNCHANGED / UPDATED / CHANGE_BLOCKED) thì tự gỡ giữ. Hủy tay vẫn dùng màn danh sách request.
 Vì sao GIỮ chứ không hủy: request đã hủy không bao giờ được import tạo lại (CANCELLED_EXISTS). Mã khách tạm thời ra CODE_NOT_FOUND
 (đồng bộ IFS thiếu) sẽ hủy hàng loạt không phục hồi được. Hàng đã xuất (PARTIAL, nhận / trả ở 268 / 269) không bị đụng.
 Patch tại chỗ (đúng 1 đoạn mỗi procedure, THROW 62732 nếu khác): _Import (sau 272), _Issue (sau 269), _Queue (sau 269).
 Requires 269 và 272. THROW 62730-62735. SQL Server 2016 RTM. Re-runnable. Rollback: Rollback/273_ROLLBACK.sql (mất trạng thái giữ).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62734,N'Migration 273 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('269','272'))<>2
    THROW 62735,N'Cần áp dụng migration 269 và 272 trước migration 273.',1;
GO
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'ImportHoldCode') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD ImportHoldCode varchar(30) NULL,
        ImportHoldMessage nvarchar(400) NULL, ImportHoldAtUtc datetime2(3) NULL;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1),ProcName nvarchar(200),OldText nvarchar(max),NewText nvarchar(max));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_CustomerOrderPartRequest_Import',
     N'/* Orphans: a request whose source line was deleted or delivered.',
     N'/* Dòng đơn không còn xác định được (NO_RULE, CODE_NOT_FOUND, ...) nhưng request cũ chưa xuất xong: GIỮ request
           (không xuất được theo dữ liệu cũ), không hủy. Dòng đơn hợp lệ trở lại thì tự gỡ giữ. (migration 273) */
        UPDATE q
           SET ImportHoldCode=w.ResultCode,
               ImportHoldMessage=LEFT(w.[Message],400),
               ImportHoldAtUtc=CASE WHEN q.ImportHoldCode=w.ResultCode THEN q.ImportHoldAtUtc ELSE SYSUTCDATETIME() END,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.Status IN(''REQUESTED'',''PARTIAL'')
          AND w.ResultCode IN(''NO_RULE'',''CODE_NOT_FOUND'',''MULTIPLE_STOCK_PART'',''QTY_CONVERSION'',''INVALID_ROW'',''FG_DIRECT'')
          AND ISNULL(q.ImportHoldCode,'''')<>w.ResultCode;

        UPDATE w
           SET [Message]=LEFT(w.[Message]+N'' Yêu cầu ''+q.RequestNo+N'' đang bị GIỮ, không xuất được cho tới khi dòng đơn hợp lệ trở lại.'',400)
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.Status IN(''REQUESTED'',''PARTIAL'') AND q.ImportHoldCode IS NOT NULL
          AND w.ResultCode IN(''NO_RULE'',''CODE_NOT_FOUND'',''MULTIPLE_STOCK_PART'',''QTY_CONVERSION'',''INVALID_ROW'',''FG_DIRECT'');

        UPDATE w SET [Message]=LEFT(w.[Message]+N'' Đã gỡ trạng thái giữ của yêu cầu ''+q.RequestNo+N''.'',400)
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.ImportHoldCode IS NOT NULL AND w.ResultCode IN(''UNCHANGED'',''UPDATED'',''CHANGE_BLOCKED'');

        UPDATE q
           SET ImportHoldCode=NULL,ImportHoldMessage=NULL,ImportHoldAtUtc=NULL,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.ImportHoldCode IS NOT NULL AND w.ResultCode IN(''UNCHANGED'',''UPDATED'',''CHANGE_BLOCKED'');

        /* Orphans: a request whose source line was deleted or delivered.'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',
     N'SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc',
     N'/* Dòng đơn không còn hợp lệ (migration 273): request bị GIỮ thì không xuất. */
  DECLARE @HoldMsg nvarchar(500)=(SELECT CONCAT(N''Request đang bị GIỮ do dòng đơn không còn hợp lệ ('',ImportHoldCode,N''): '',ImportHoldMessage,
                                  N'' Sửa rule / mã rồi upload lại đơn, hoặc hủy request.'')
                                  FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId=@RequestId AND ImportHoldCode IS NOT NULL);
  IF @HoldMsg IS NOT NULL THROW 62730,@HoldMsg,1;

  SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,
        q.ImportHoldCode,q.ImportHoldMessage,');
    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(max),@New nvarchar(max),@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,OldText,NewText FROM @Patch ORDER BY Id;
    OPEN p;
    FETCH NEXT FROM p INTO @Proc,@Old,@New;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 62731,@Msg,1; END;
        IF CHARINDEX(N'ImportHoldCode',@Def)=0
        BEGIN
            IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
            BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn cần vá. Dừng để tránh sửa nhầm.'); THROW 62732,@Msg,1; END;
            SET @Def=REPLACE(@Def,@Old,@New);
            SET @At=CHARINDEX(N'CREATE',@Def);
            IF @At>0 AND SUBSTRING(@Def,@At,40) LIKE N'CREATE%PROC%' SET @Def=STUFF(@Def,@At,6,N'ALTER');
            ELSE BEGIN SET @Msg=CONCAT(N'Không chuyển được ',@Proc,N' sang ALTER.'); THROW 62733,@Msg,1; END;
            EXEC sys.sp_executesql @Def;
        END;
        FETCH NEXT FROM p INTO @Proc,@Old,@New;
    END;
    CLOSE p; DEALLOCATE p;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='273')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('273',N'Customer order PART import: hold requests whose order line is no longer resolvable');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='273';
GO
