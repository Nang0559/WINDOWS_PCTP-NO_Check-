/* Rollback 273: gỡ trạng thái GIỮ của request CORQ (mất giá trị ImportHold*). Chạy lại import sẽ không tự giữ nữa. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62734,N'Rollback 273 chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1),ProcName nvarchar(200),OldText nvarchar(max),NewText nvarchar(max));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_CustomerOrderPartRequest_Import',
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

        /* Orphans: a request whose source line was deleted or delivered.',
     N'/* Orphans: a request whose source line was deleted or delivered.'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',
     N'/* Dòng đơn không còn hợp lệ (migration 273): request bị GIỮ thì không xuất. */
  DECLARE @HoldMsg nvarchar(500)=(SELECT CONCAT(N''Request đang bị GIỮ do dòng đơn không còn hợp lệ ('',ImportHoldCode,N''): '',ImportHoldMessage,
                                  N'' Sửa rule / mã rồi upload lại đơn, hoặc hủy request.'')
                                  FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId=@RequestId AND ImportHoldCode IS NOT NULL);
  IF @HoldMsg IS NOT NULL THROW 62730,@HoldMsg,1;

  SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc',
     N'SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,
        q.ImportHoldCode,q.ImportHoldMessage,',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,');
    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(max),@New nvarchar(max),@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,OldText,NewText FROM @Patch ORDER BY Id;
    OPEN p;
    FETCH NEXT FROM p INTO @Proc,@Old,@New;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 62731,@Msg,1; END;
        IF CHARINDEX(N'ImportHoldCode',@Def)>0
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
    IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'ImportHoldCode') IS NOT NULL
    BEGIN
        EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequest DROP COLUMN ImportHoldCode, ImportHoldMessage, ImportHoldAtUtc;');
    END;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='273';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
