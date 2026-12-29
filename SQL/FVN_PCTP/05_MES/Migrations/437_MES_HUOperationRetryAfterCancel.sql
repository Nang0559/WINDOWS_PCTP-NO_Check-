/* 437 - Cho phép tạo lại chứng từ HU khi chứng từ cùng IdempotencyKey đã CANCELLED.
   Không đụng AddLine/guard DRAFT. Mặc định @Commit=0: vá + test + ROLLBACK.
   Dữ liệu test luôn được hoàn tác, kể cả khi @Commit=1. Rollback: Rollback/437_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET ANSI_WARNINGS ON; SET ANSI_PADDING ON; SET CONCAT_NULL_YIELDS_NULL ON;
DECLARE @Commit bit=0;
DECLARE @Ip nvarchar(48)=CONVERT(nvarchar(48),CONNECTIONPROPERTY('local_net_address')),
        @Port int=CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),
        @XIp nvarchar(48)=ISNULL(CONVERT(nvarchar(48),SESSION_CONTEXT(N'FVN_TARGET_IP')),N'192.168.200.14'),
        @XPort int=ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TARGET_PORT')),63650),
        @XDb sysname=ISNULL(CONVERT(sysname,SESSION_CONTEXT(N'FVN_TARGET_DB')),N'FVN_PCTP');
IF @Port<0 SET @Port=@Port+65536;
IF @Ip IS NULL OR @Port IS NULL OR @Ip<>@XIp OR @Port<>@XPort OR DB_NAME()<>@XDb
    THROW 68900,N'Sai đích (ip/port/db). Kết nối bằng TCP.',1;
IF @@TRANCOUNT<>0 THROW 69901,N'Đang có transaction mở.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='437' AND MigrationName<>N'HU operation retry after cancel')
    THROW 69908,N'Số 437 đã dùng cho việc khác.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='437')
    THROW 69909,N'437 đã có trong ledger, không chạy lại.',1;

BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_FixLo3Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_FixLo3Backup(MigrationVersion varchar(10) NOT NULL,ObjectName nvarchar(400) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,DefinitionAfter nvarchar(max) NULL);
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P'));
DECLARE @Anchor nvarchar(100)=N'IF @OperationId IS NOT NULL';
IF @Def IS NULL THROW 69902,N'Không đọc được định nghĩa SP Create.',1;
IF CHARINDEX(N'_RETRY */',@Def)=0
BEGIN
    IF (LEN(@Def)-LEN(REPLACE(@Def,@Anchor,N'')))/LEN(@Anchor)<>1
        THROW 69903,N'Mốc vá lệch so với SP thật; dừng, không ghi gì.',1;
    INSERT MES.FVN_FixLo3Backup(MigrationVersion,ObjectName,DefinitionBefore) VALUES('437',N'MES.usp_FVN_HandlingUnitOperation_Create',@Def);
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
    UPDATE MES.FVN_FixLo3Backup SET DefinitionAfter=OBJECT_DEFINITION(OBJECT_ID(ObjectName)) WHERE MigrationVersion='437';
END;

/* test trong savepoint */
SAVE TRANSACTION Test437;
DECLARE @Key nvarchar(180)=N'T437-'+CONVERT(nvarchar(36),NEWID()),@A bigint,@B bigint,@C bigint;
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'T437',@Key,N't437',@A OUTPUT;
EXEC MES.usp_FVN_HandlingUnitOperation_Cancel @A,N't437',N'T437';
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'T437',@Key,N't437',@B OUTPUT;
EXEC MES.usp_FVN_HandlingUnitOperation_Create N'VN2W','SPLIT',N'T437',@Key,N't437',@C OUTPUT;
IF @B=@A OR @C<>@B OR NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@B AND OperationStatus='DRAFT')
    THROW 69905,N'FAIL: test tạo lại sau hủy.',1;
ROLLBACK TRANSACTION Test437;
PRINT N'437 test PASS';

IF @Commit=1
BEGIN
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('437',N'HU operation retry after cancel');
    COMMIT TRANSACTION; PRINT N'437 COMMITTED';
END
ELSE
BEGIN
    ROLLBACK TRANSACTION; PRINT N'437 ROLLBACK (chưa ghi gì)';
END;
