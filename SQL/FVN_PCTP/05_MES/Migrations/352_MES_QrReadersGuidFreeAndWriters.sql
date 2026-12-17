/* 352 - Reader/Writer còn lại để bật tiền tố mới (kết quả Diagnostics/352_QR_READER_LINES_READONLY.sql trên DB thật):
   BẮT BUỘC (reader; thiếu một cái thì 352 KHÔNG ghi sổ):
     MES.usp_FVN_Delivery_ScanAndAllocate           : QR FVNFG|LOT|STT không có GUID -> tra HU bằng QrPayload (UQ_FVN_HandlingUnit_Qr) rồi lấy HandlingUnitUid;
                                                      phần còn lại của thủ tục giữ nguyên (vẫn so cả HandlingUnitUid và QrPayload).
     MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit  : như trên + chấp nhận tiền tố FVNFG| ở bước kiểm định dạng (lỗi 58340).
     MES.usp_FVN_ComponentHU_LabelData              : TemNo đọc cả FVN|LOT|STT (trước chỉ FVN1|).
   TÙY CHỌN (writer; không khớp thì bỏ qua, in cảnh báo; công tắc tắt = không đổi hành vi vì ufn_FVN_BuildTemQr rơi về FVN1|):
     MES.usp_FVN_ComponentLot_IssueTem              : dựng QR qua ufn_FVN_BuildTemQr('COMPONENT',...) (tôn trọng công tắc COMPONENT).
     MES.usp_FVN_ComponentLot_SyncTemHandlingUnit   : như trên cho tem phần còn lại khi nhận một phần.
   Mỗi module: sao lưu định nghĩa trước khi vá (MES.FVN_QrReader352Backup), thay thế ĐÚNG MỘT lần mỗi đoạn (không khớp = dừng module đó, không đoán),
   đánh dấu /* 352 */, chạy lại an toàn. Không đổi dữ liệu. KHÔNG bật công tắc. Yêu cầu 349, 350, 351. SQL Server 2016 RTM (không CREATE OR ALTER).
   Rollback: Rollback/352_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65200,N'Migration 352 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='351') THROW 65201,N'Cần migration 351 trước 352.',1;
IF OBJECT_ID(N'MES.ufn_FVN_BuildTemQr',N'FN') IS NULL OR OBJECT_ID(N'dbo.FVN_QrPrefix',N'U') IS NULL THROW 65202,N'Thiếu ufn_FVN_BuildTemQr / FVN_QrPrefix (348, 349).',1;
GO
IF OBJECT_ID(N'MES.FVN_QrReader352Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrReader352Backup
    (
        ModuleName sysname NOT NULL, DefinitionBefore nvarchar(max) NOT NULL,
        BackedUpAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_QrReader352Backup_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_QrReader352Backup PRIMARY KEY(ModuleName)
    );
GO
IF OBJECT_ID(N'dbo.usp_FVN_352_PatchProc',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_352_PatchProc AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_352_PatchProc
    @Proc sysname, @Old1 nvarchar(max), @New1 nvarchar(max), @Old2 nvarchar(max), @New2 nvarchar(max), @Status nvarchar(400) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id int=OBJECT_ID(@Proc,N'P'), @def nvarchar(max), @new nvarchar(max), @occ int, @pos int;
    SET @Status=N'ERROR';
    IF @id IS NULL BEGIN SET @Status=N'MISSING: không tìm thấy thủ tục'; RETURN; END;
    SET @def=OBJECT_DEFINITION(@id);
    IF CHARINDEX(N'/* 352 */',@def)>0 BEGIN SET @Status=N'ALREADY'; RETURN; END;
    SET @occ=(LEN(@def)-LEN(REPLACE(@def,@Old1,N'')))/NULLIF(LEN(@Old1),0);
    IF ISNULL(@occ,0)<>1 BEGIN SET @Status=N'NOMATCH: đoạn 1 xuất hiện '+CONVERT(nvarchar(10),ISNULL(@occ,0))+N' lần (cần đúng 1)'; RETURN; END;
    IF @Old2 IS NOT NULL
    BEGIN
        SET @occ=(LEN(@def)-LEN(REPLACE(@def,@Old2,N'')))/NULLIF(LEN(@Old2),0);
        IF ISNULL(@occ,0)<>1 BEGIN SET @Status=N'NOMATCH: đoạn 2 xuất hiện '+CONVERT(nvarchar(10),ISNULL(@occ,0))+N' lần (cần đúng 1)'; RETURN; END;
    END;
    SET @new=REPLACE(@def,@Old1,@New1);
    IF @Old2 IS NOT NULL SET @new=REPLACE(@new,@Old2,@New2);   -- cả hai đoạn đổi trong CÙNG một lần ALTER
    SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@new,400)));
    IF @pos=0
    BEGIN
        SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@new,400)));
        IF @pos=0 BEGIN SET @Status=N'NOMATCH: không nhận ra CREATE/ALTER ở đầu định nghĩa'; RETURN; END;
        SET @new=STUFF(@new,@pos,6,N'ALTER');
    END;
    SET @new=@new+NCHAR(13)+NCHAR(10)+N'/* 352 */';
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_QrReader352Backup WHERE ModuleName=@Proc)
        INSERT MES.FVN_QrReader352Backup(ModuleName,DefinitionBefore) VALUES(@Proc,@def);
    BEGIN TRY
        EXEC sys.sp_executesql @new;
        SET @Status=N'PATCHED';
    END TRY
    BEGIN CATCH
        SET @Status=N'FAILED: '+ERROR_MESSAGE();
    END CATCH;
END;
GO
DECLARE @p TABLE(Seq int IDENTITY(1,1) PRIMARY KEY, ModuleName sysname, IsRequired bit, Old1 nvarchar(max), New1 nvarchar(max), Old2 nvarchar(max), New2 nvarchar(max));
DECLARE @r TABLE(ModuleName sysname, IsRequired bit, Status nvarchar(400));
INSERT @p(ModuleName,IsRequired,Old1,New1,Old2,New2) VALUES
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',1,
        N'SET @ContainerUid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));',
        N'SET @ContainerUid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36)); IF @ContainerUid IS NULL AND LEFT(@QrPayload,6)=N''FVNFG|'' SELECT @ContainerUid=h352.HandlingUnitUid FROM MES.FVN_HandlingUnit h352 WHERE h352.QrPayload=@QrPayload;',
        NULL,
        NULL),
    (N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',1,
        N'SET @Uid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));',
        N'SET @Uid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36)); IF @Uid IS NULL AND LEFT(@QrPayload,6)=N''FVNFG|'' SELECT @Uid=h352.HandlingUnitUid FROM MES.FVN_HandlingUnit h352 WHERE h352.QrPayload=@QrPayload;',
        N'IF LEFT(@QrPayload,7)<>N''FVN-HU:'' OR @Uid IS NULL THROW 58340,',
        N'IF (LEFT(@QrPayload,7)<>N''FVN-HU:'' AND LEFT(@QrPayload,6)<>N''FVNFG|'') OR @Uid IS NULL THROW 58340,'),
    (N'MES.usp_FVN_ComponentHU_LabelData',1,
        N'CASE WHEN h.QrPayload LIKE N''FVN1|%|%''',
        N'CASE WHEN (h.QrPayload LIKE N''FVN1|%|%'' OR h.QrPayload LIKE N''FVN|%|%'')',
        NULL,
        NULL),
    (N'MES.usp_FVN_ComponentLot_IssueTem',0,
        N'DECLARE @Qr nvarchar(500) = N''FVN1|'' + @LotNo + N''|'' + CONVERT(nvarchar(10), @TemNo);',
        N'DECLARE @Qr nvarchar(500) = COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'', @LotNo, @TemNo), N''FVN1|'' + @LotNo + N''|'' + CONVERT(nvarchar(10), @TemNo));',
        NULL,
        NULL),
    (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',0,
        N'SET @NewQr=CONCAT(N''FVN1|'',@LotNo,N''|'',CONVERT(nvarchar(10),@NewTemNo));',
        N'SET @NewQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NewTemNo),CONCAT(N''FVN1|'',@LotNo,N''|'',CONVERT(nvarchar(10),@NewTemNo)));',
        NULL,
        NULL);
DECLARE @m sysname,@req bit,@o1 nvarchar(max),@n1 nvarchar(max),@o2 nvarchar(max),@n2 nvarchar(max),@st nvarchar(400);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ModuleName,IsRequired,Old1,New1,Old2,New2 FROM @p ORDER BY Seq;
OPEN c; FETCH NEXT FROM c INTO @m,@req,@o1,@n1,@o2,@n2;
WHILE @@FETCH_STATUS=0
BEGIN
    EXEC dbo.usp_FVN_352_PatchProc @Proc=@m,@Old1=@o1,@New1=@n1,@Old2=@o2,@New2=@n2,@Status=@st OUTPUT;
    INSERT @r VALUES(@m,@req,@st);
    IF @st NOT IN(N'PATCHED',N'ALREADY') PRINT CONCAT(N'352: ',CASE WHEN @req=1 THEN N'BẮT BUỘC - ' ELSE N'tùy chọn - ' END,@m,N' -> ',@st);
    FETCH NEXT FROM c INTO @m,@req,@o1,@n1,@o2,@n2;
END;
CLOSE c; DEALLOCATE c;
SELECT ModuleName,IsRequired,Status FROM @r ORDER BY IsRequired DESC,ModuleName;
GO
DROP PROCEDURE dbo.usp_FVN_352_PatchProc;
GO
/* Ghi sổ CHỈ khi 3 reader bắt buộc đã mang dấu vá (cùng batch: THROW dừng batch nên không tới INSERT). */
IF EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate')          AND definition NOT LIKE N'%/* 352 */%')
   OR EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit') AND definition NOT LIKE N'%/* 352 */%')
   OR EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData')              AND definition NOT LIKE N'%/* 352 */%')
    THROW 65240,N'352: còn reader bắt buộc chưa vá (xem bảng kết quả/PRINT phía trên); KHÔNG ghi sổ migration, KHÔNG bật tiền tố mới.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='352')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('352',N'QR readers: FG delivery scan without GUID, component label TemNo; writers via BuildTemQr');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='352';
GO
