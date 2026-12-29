/* 437 - Cho phép tạo lại chứng từ HU khi chứng từ cùng IdempotencyKey đã CANCELLED.
   Giữ nguyên mọi guard (AddLine vẫn chỉ nhận DRAFT). DRAFT/POSTED vẫn replay như cũ.
   Mặc định @Commit=0: vá + kiểm thử + ROLLBACK. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
DECLARE @Commit bit=0;
IF DB_NAME()<>N'FVN_PCTP_QA' THROW 69900,N'Chỉ chạy trên FVN_PCTP_QA.',1;
IF @@TRANCOUNT<>0 THROW 69901,N'Đang có transaction mở.',1;

IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='437' AND MigrationName<>N'HU operation retry after cancel')
    THROW 69908,N'Số 437 đã dùng cho việc khác.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='437')
    THROW 69909,N'437 đã có trong ledger, không chạy lại.',1;

BEGIN TRANSACTION;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P'));
DECLARE @Anchor nvarchar(100)=N'IF @OperationId IS NOT NULL';
IF @Def IS NULL THROW 69902,N'Không đọc được định nghĩa SP Create.',1;

/* FVN432/436_RETRY = cùng nội dung mang số cũ; đã có thì không vá lần hai */
IF CHARINDEX(N'FVN437_RETRY',@Def)=0 AND CHARINDEX(N'FVN436_RETRY',@Def)=0 AND CHARINDEX(N'FVN432_RETRY',@Def)=0
BEGIN
    IF (LEN(@Def)-LEN(REPLACE(@Def,@Anchor,N'')))/LEN(@Anchor)<>1
        THROW 69903,N'Mốc vá lệch so với SP thật; dừng, không ghi gì.',1;
    DECLARE @Fix nvarchar(max)=N'/* FVN437_RETRY */
        DECLARE @BaseKey nvarchar(180)=@IdempotencyKey,@Retry int=1;
        WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation
                     WHERE OperationId=@OperationId AND OperationStatus=''CANCELLED'')
        BEGIN
            SET @Retry+=1;
            IF LEN(@BaseKey)>170 OR @Retry>99 THROW 60013,N''Không tạo được khóa thử lại cho chứng từ HU đã hủy.'',1;
            SET @IdempotencyKey=@BaseKey+N''#R''+CONVERT(nvarchar(3),@Retry);
            SET @OperationId=NULL;
            SELECT @OperationId=OperationId FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
            WHERE IdempotencyKey=@IdempotencyKey;
        END;
        ';
    SET @Def=REPLACE(@Def,@Anchor,@Fix+@Anchor);
    DECLARE @P int=PATINDEX(N'%CREATE%PROC%',@Def);
    IF @P=0 THROW 69904,N'Không tìm thấy CREATE PROCEDURE.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;

/* Kiểm thử: tạo -> hủy -> tạo lại cùng khóa */
DECLARE @Key nvarchar(180)=N'QA437-'+CONVERT(nvarchar(36),NEWID()),@A bigint,@B bigint,@C bigint;
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'QA437',@Key,N'qa437',@A OUTPUT;
EXEC MES.usp_FVN_HandlingUnitOperation_Cancel @A,N'qa437',N'QA437';
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'QA437',@Key,N'qa437',@B OUTPUT;
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'QA437',@Key,N'qa437',@C OUTPUT;
IF @B=@A OR NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@B AND OperationStatus='DRAFT')
    THROW 69905,N'FAIL: tạo lại sau hủy không ra DRAFT mới.',1;
IF @C<>@B THROW 69906,N'FAIL: replay DRAFT không idempotent.',1;
SELECT N'PASS' AS Result,@A AS CancelledId,@B AS NewDraftId,@C AS ReplayId;

IF @Commit=1
BEGIN
    /* bỏ dữ liệu test nhưng giữ bản vá: hủy DRAFT test (chứng từ HU không được xóa) */
    EXEC MES.usp_FVN_HandlingUnitOperation_Cancel @B,N'qa437',N'QA437 cleanup';
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('437',N'HU operation retry after cancel');
    COMMIT;
    SELECT N'COMMITTED' AS Result;
END
ELSE
BEGIN
    /* guard âm: AddLine trên chứng từ CANCELLED vẫn phải chặn (lỗi này tự rollback) */
    BEGIN TRY
        EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @A,1,'SOURCE',1,712,N'22132-KWN-9000',1,N'qa437';
        THROW 69907,N'FAIL: guard DRAFT không chặn.',1;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK;
        IF ERROR_NUMBER()<>60022 THROW;
        SELECT N'PASS: guard 60022 còn nguyên; đã ROLLBACK' AS Result;
    END CATCH;
END;
SELECT @@TRANCOUNT AS OpenTran,
       CHARINDEX(N'_RETRY */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create'))) AS PatchPresent,
       (SELECT COUNT(*) FROM MES.FVN_HandlingUnitOperation WHERE CreatedBy=N'qa437') AS QaRows;
