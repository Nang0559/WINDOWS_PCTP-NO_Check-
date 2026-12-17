/* 350 - Một đường cấp QR cho mọi HU (linh kiện / bán thành phẩm / thành phẩm) + gán mã lô ghép khi MERGE.
   1. MES.usp_FVN_HandlingUnit_AllocateQr: chọn mã lô (mã lô ghép GH- khi MERGE khác LOT, kế thừa GH- khi SPLIT từ tem ghép),
      lấy STT kế tiếp (usp_FVN_Tem_NextTemNo, có khóa) và dựng QR <tiền tố>|<mã lô>|<STT>. Trả NULL khi loại tem CHƯA bật tiền tố mới
      (FVN_QrPrefix.IsEmitted=1 cho hàng KHÔNG phải alias) => caller giữ QR cũ FVN-HU:<GUID>. Công tắc tắt = không đổi hành vi.
   2. Vá 2 thủ tục đang chạy bằng thay thế đúng-một-lần các dòng đơn (dừng nếu không khớp, chạy lại an toàn):
        MES.usp_FVN_HandlingUnitOperation_CreateOutput (tách / ghép, 347)  -> gọi AllocateQr, ghi MergedLotCode khi INSERT HU
        MES.usp_FVN_ComponentLot_SyncTemHandlingUnit   (nhận một phần, 338) -> gọi AllocateQr cho HU phần nhận
   3. dbo.usp_FVN_QrPrefix_SetEmit: bật/tắt tiền tố mới theo loại, có nhật ký; bật cần @ReadersDeployed=1 (C# + SQL reader đã deploy, xem 351).
   Không đổi tồn kho, HU cũ, QR đã in. Yêu cầu 347, 348, 349. SQL Server 2016. Rollback: Rollback/350_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65000,N'Migration 350 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='349')
    THROW 65001,N'Cần migration 349 trước 350.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_MergedLot_Issue',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P') IS NULL
    THROW 65002,N'Thiếu thủ tục nền (CreateOutput / SyncTemHandlingUnit / MergedLot_Issue / Tem_NextTemNo).',1;
GO

IF OBJECT_ID(N'dbo.FVN_QrPrefixChangeLog',N'U') IS NULL
    CREATE TABLE dbo.FVN_QrPrefixChangeLog
    (
        LogId bigint IDENTITY(1,1) CONSTRAINT PK_FVN_QrPrefixChangeLog PRIMARY KEY,
        Kind varchar(20) NOT NULL, EmitCanonical bit NOT NULL,
        ActorCode nvarchar(128) NOT NULL, Note nvarchar(400) NULL,
        ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_QrPrefixChangeLog_At DEFAULT SYSUTCDATETIME()
    );
GO

/* ---------- 1. Bộ cấp QR duy nhất ---------- */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AllocateQr',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_AllocateQr AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_AllocateQr
    @SiteCode nvarchar(30), @OperationId bigint = NULL, @LotType varchar(12), @LotCode nvarchar(120),
    @MergedLotCode nvarchar(120) OUTPUT, @QrPayload nvarchar(120) OUTPUT, @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @MergedLotCode=NULL; SET @QrPayload=NULL; SET @TemNo=NULL;
    IF XACT_STATE()=0 THROW 65010,N'AllocateQr phải chạy trong giao dịch của chứng từ tạo HU.',1;
    DECLARE @Kind varchar(20)=CASE WHEN @LotType='FG' THEN 'FG' WHEN @LotType='WIP' THEN 'WIP' ELSE 'COMPONENT' END;
    DECLARE @Prefix nvarchar(16);
    SELECT TOP(1) @Prefix=Prefix FROM dbo.FVN_QrPrefix
    WHERE Kind=@Kind AND IsLegacy=0 AND IsEmitted=1 AND Prefix LIKE N'%|';
    IF @Prefix IS NULL RETURN;                               -- tiền tố mới chưa bật cho loại này: giữ QR cũ
    IF NULLIF(LTRIM(RTRIM(@LotCode)),N'') IS NULL OR CHARINDEX(N'|',@LotCode)>0
        THROW 65011,N'Mã lô không hợp lệ để dựng QR tem (rỗng hoặc có ký tự |).',1;

    IF @OperationId IS NOT NULL
    BEGIN
        DECLARE @OpType varchar(12),@LotCnt int,@MergedCnt int,@MergedAny nvarchar(120),@SrcCnt int,@SrcMergedCnt int;
        SELECT @OpType=OperationType FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
        SELECT @LotCnt=COUNT(DISTINCT l.MaterialLotId),@SrcCnt=COUNT(DISTINCT l.HandlingUnitId),
               @SrcMergedCnt=COUNT(DISTINCT CASE WHEN h.MergedLotCode IS NOT NULL THEN l.HandlingUnitId END),
               @MergedCnt=COUNT(DISTINCT h.MergedLotCode),@MergedAny=MAX(h.MergedLotCode)
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
        WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE';
        IF @OpType='MERGE' AND ISNULL(@LotCnt,0)>1
        BEGIN
            /* Ghép khác LOT: một mã lô ghép MỚI, đặt đúng vị trí mã lô của QR. */
            DECLARE @Actor nvarchar(128)=ISNULL(NULLIF(CONVERT(nvarchar(128),SESSION_CONTEXT(N'FVN_ACTOR')),N''),
                                                (SELECT CreatedBy FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId));
            /* Các lần CreateOutput khác của CÙNG chứng từ dùng lại mã đã cấp (ghép nhiều HU đầu ra: mỗi HU một mã mới là sai). */
            SELECT TOP(1) @MergedLotCode=h.MergedLotCode
            FROM MES.FVN_HandlingUnitOperationLine l JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT' AND h.MergedLotCode IS NOT NULL;
            IF @MergedLotCode IS NULL
                EXEC MES.usp_FVN_MergedLot_Issue @SiteCode=@SiteCode,@CreatedBy=@Actor,@MergedLotCode=@MergedLotCode OUTPUT;
        END
        ELSE IF ISNULL(@SrcCnt,0)>0 AND @SrcMergedCnt=@SrcCnt AND @MergedCnt=1
            SET @MergedLotCode=@MergedAny;                   -- tách (hoặc ghép cùng LOT) từ tem ghép: giữ mã GH-, STT kế tiếp
    END;

    DECLARE @Key nvarchar(120)=ISNULL(@MergedLotCode,LTRIM(RTRIM(@LotCode)));
    EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@Key,@TemNo=@TemNo OUTPUT;
    SET @QrPayload=@Prefix+@Key+N'|'+CONVERT(nvarchar(9),@TemNo);
    IF LEN(@QrPayload)>120 THROW 65012,N'QR tem dài quá 120 ký tự.',1;
END;
GO

/* ---------- 2. Vá thủ tục đang chạy (thay thế đúng một lần, dòng đơn) ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_350_PatchProc',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_350_PatchProc AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_350_PatchProc @Proc sysname, @Old nvarchar(max), @New nvarchar(max), @Marker nvarchar(60),
    @Old2 nvarchar(max)=NULL, @New2 nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id int=OBJECT_ID(@Proc,N'P'), @def nvarchar(max), @pos int, @occ int;
    IF @id IS NULL THROW 65020,N'Không tìm thấy thủ tục cần vá.',1;
    SET @def=OBJECT_DEFINITION(@id);
    IF CHARINDEX(@Marker,@def)>0 RETURN;                     -- đã vá
    SET @occ=(LEN(@def)-LEN(REPLACE(@def,@Old,N'')))/NULLIF(LEN(@Old),0);
    IF ISNULL(@occ,0)<>1 THROW 65021,N'Định nghĩa thủ tục không chứa đúng một lần đoạn cần thay; dừng thay vì đoán.',1;
    SET @def=REPLACE(@def,@Old,@New);
    IF @Old2 IS NOT NULL   -- cặp thay thế thứ hai áp dụng trong CÙNG một lần ALTER (cột + VALUES phải đổi cùng lúc, nếu không INSERT sai số cột)
    BEGIN
        SET @occ=(LEN(@def)-LEN(REPLACE(@def,@Old2,N'')))/NULLIF(LEN(@Old2),0);
        IF ISNULL(@occ,0)<>1 THROW 65023,N'Định nghĩa thủ tục không chứa đúng một lần đoạn thay thứ hai; dừng thay vì đoán.',1;
        SET @def=REPLACE(@def,@Old2,@New2);
    END;
    SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@def,400)));
    IF @pos=0
    BEGIN
        SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@def,400)));
        IF @pos=0 THROW 65022,N'Không nhận ra từ khóa CREATE/ALTER ở đầu định nghĩa.',1;
        SET @def=STUFF(@def,@pos,6,N'ALTER');
    END;
    EXEC sys.sp_executesql @def;
END;
GO
DECLARE @new nvarchar(max), @old nvarchar(max);
/* 2a. CreateOutput: QR + mã lô ghép */
SET @old=N'SET @QrPayload=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);';
SET @new=N'DECLARE @M350Merged nvarchar(120),@M350Tem int,@M350Lot nvarchar(120)=COALESCE(@BusinessCode,@LotNo); /* 350 */ '
 +N'EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@Site,@OperationId=@OperationId,@LotType=@LotType,@LotCode=@M350Lot,'
 +N'@MergedLotCode=@M350Merged OUTPUT,@QrPayload=@QrPayload OUTPUT,@TemNo=@M350Tem OUTPUT; '
 +N'IF @QrPayload IS NULL SET @QrPayload=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);';
EXEC dbo.usp_FVN_350_PatchProc N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',@old,@new,N'/* 350 */';
GO
DECLARE @new nvarchar(max), @old nvarchar(max);
DECLARE @old2 nvarchar(max), @new2 nvarchar(max);
SET @old=N'CreatedBy,SealedBy,SealedAtUtc)';
SET @new=N'CreatedBy,SealedBy,SealedAtUtc,MergedLotCode)';
SET @old2=N'VALUES(@Uid,@Site,@ContainerCode,@QrPayload,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());';
SET @new2=N'VALUES(@Uid,@Site,@ContainerCode,@QrPayload,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME(),@M350Merged);';
EXEC dbo.usp_FVN_350_PatchProc N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',@old,@new,N'SealedAtUtc,MergedLotCode)',@old2,@new2;
GO
/* 2b. Nhận một phần linh kiện: HU phần nhận mang QR FVN|LOT|STT khi bật tiền tố mới */
DECLARE @new nvarchar(max), @old nvarchar(max);
SET @old=N'SET @ReceivedQr=CONCAT(N''FVN-HU:'',CONVERT(nvarchar(36),@NewUid));';
SET @new=N'DECLARE @M350Merged nvarchar(120),@M350Tem int; /* 350 */ '
 +N'EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@Site,@OperationId=NULL,@LotType=''RAW'',@LotCode=@InternalLot,'
 +N'@MergedLotCode=@M350Merged OUTPUT,@QrPayload=@ReceivedQr OUTPUT,@TemNo=@M350Tem OUTPUT; '
 +N'IF @ReceivedQr IS NULL SET @ReceivedQr=CONCAT(N''FVN-HU:'',CONVERT(nvarchar(36),@NewUid));';
EXEC dbo.usp_FVN_350_PatchProc N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',@old,@new,N'/* 350 */';
GO
DROP PROCEDURE dbo.usp_FVN_350_PatchProc;
GO

/* ---------- 3. Công tắc tiền tố mới theo loại ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_QrPrefix_SetEmit',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_QrPrefix_SetEmit AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_QrPrefix_SetEmit
    @Kind varchar(20), @Emit bit, @ActorCode nvarchar(128), @ReaderDeployed bit = 0, @Note nvarchar(400) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Kind NOT IN('COMPONENT','FG','WIP') THROW 65030,N'Kind phải là COMPONENT, FG hoặc WIP.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 65031,N'Thiếu ActorCode.',1;
    IF @Emit=1 AND ISNULL(@ReaderDeployed,0)<>1
        THROW 65032,N'Chỉ bật tiền tố mới sau khi mọi reader C# và SQL đã deploy (351 báo 0 reader còn hard-code); truyền @ReaderDeployed=1 để xác nhận.',1;
    BEGIN TRANSACTION;
    UPDATE dbo.FVN_QrPrefix SET IsEmitted=@Emit WHERE Kind=@Kind AND IsLegacy=0 AND Prefix LIKE N'%|';
    IF @@ROWCOUNT<>1 THROW 65033,N'Không tìm thấy đúng một tiền tố chuẩn của loại này.',1;
    UPDATE dbo.FVN_QrPrefix SET IsEmitted=CONVERT(bit,1-@Emit) WHERE Kind=@Kind AND IsLegacy=1;
    INSERT dbo.FVN_QrPrefixChangeLog(Kind,EmitCanonical,ActorCode,Note) VALUES(@Kind,@Emit,@ActorCode,@Note);
    COMMIT;
    SELECT Prefix,Kind,IsLegacy,IsEmitted FROM dbo.FVN_QrPrefix ORDER BY Kind,IsLegacy;
END;
GO
IF CHARINDEX(N'/* 350 */',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P')),N''))=0
   OR CHARINDEX(N'SealedAtUtc,MergedLotCode)',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P')),N''))=0
   OR CHARINDEX(N'/* 350 */',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P')),N''))=0
    THROW 65040,N'350 chưa vá đủ CreateOutput/SyncTemHandlingUnit (xem lỗi phía trên); KHÔNG ghi sổ migration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('350',N'HU QR allocator + merged lot on MERGE + emit switch');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350';
GO
