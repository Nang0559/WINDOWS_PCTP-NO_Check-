/* 354 - usp_FVN_Tem_NextTemNo dùng được index UQ_FVN_HandlingUnit_Qr.
   Bản 349 nối hàm LEFT(h.QrPayload,n)=... lên cột nên mỗi lần cấp số tem quét cả MES.FVN_HandlingUnit.
   Bản này thêm điều kiện LIKE <tiền tố><mã lô đã escape>|% (ESCAPE '\') để tối ưu chọn index seek, và GIỮ NGUYÊN phép so sánh chính xác cũ
   (LIKE chỉ lọc thô; kết quả không đổi). Chữ ký, khóa (usp_FVN_ComponentLot_LockTemNo) và công thức số tem không đổi.
   Không đổi dữ liệu. Cần 349. SQL Server 2016 RTM. Rollback: Rollback/354A_ROLLBACK.sql.
   Kiểm tra tương đương: Diagnostics/354_NEXTTEMNO_PARITY_READONLY.sql (chạy trước và sau, 0 dòng lệch). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65500,N'Migration 354 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='349') THROW 65501,N'Cần migration 349 trước 354.',1;
IF OBJECT_ID(N'dbo.FVN_QrPrefix',N'U') IS NULL THROW 65502,N'Thiếu dbo.FVN_QrPrefix (migration 348).',1;
/* Dựng lại khóa cấp số tem (nguyên văn 234) nếu DB thiếu. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_LockTemNo',N'P') IS NULL
BEGIN
    EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ComponentLot_LockTemNo
    @SiteCode nvarchar(30), @LotNo nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    /* Same resource name as usp_FVN_ComponentLot_IssueTem (221). Held until the caller''s transaction ends. */
    IF @@TRANCOUNT = 0 THROW 61538, ''usp_FVN_ComponentLot_LockTemNo must run inside a transaction.'', 1;
    DECLARE @Lock int, @Resource nvarchar(255) = LEFT(N''FVN_ComponentLot:'' + @SiteCode + N'':'' + @LotNo, 255);
    EXEC @Lock = sys.sp_getapplock @Resource = @Resource, @LockMode = ''Exclusive'', @LockOwner = ''Transaction'', @LockTimeout = 15000;
    IF @Lock < 0 THROW 61539, ''Cannot lock the component LOT for tem numbering.'', 1;
END');
    IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
        GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_LockTemNo TO MES_Operator;
END;
GO
/* File này từng mang số 354, trùng với 354_MES_RegisterMergedComponentQrPrefix. Nếu thủ tục đã được vá thì chỉ ghi sổ 354A. */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A')
   AND CHARINDEX(N'/* 354: lọc thô',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P')),N''))>0
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('354A',N'Tem_NextTemNo sargable pre-filter');
GO
IF OBJECT_ID(N'MES.FVN_QrWriter354Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrWriter354Backup(ModuleName sysname NOT NULL PRIMARY KEY, DefinitionBefore nvarchar(max) NOT NULL, BackedUpAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A')
    PRINT N'354 đã chạy, bỏ qua.';
ELSE
BEGIN
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_QrWriter354Backup WHERE ModuleName=N'MES.usp_FVN_Tem_NextTemNo')
        INSERT MES.FVN_QrWriter354Backup(ModuleName,DefinitionBefore)
        SELECT N'MES.usp_FVN_Tem_NextTemNo',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P'))
        WHERE OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P')) IS NOT NULL;
END
GO
IF DB_NAME()=N'FVN_PCTP' AND (OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P') IS NULL
    OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A'))
BEGIN
    DECLARE @IsNew bit=CASE WHEN OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P') IS NULL THEN 1 ELSE 0 END;
    DECLARE @Sql nvarchar(max)=N'
ALTER PROCEDURE MES.usp_FVN_Tem_NextTemNo
    @SiteCode nvarchar(30), @LotCode nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    /* 354: cùng khóa với 234 để mọi đường cấp số loại trừ nhau. */
    EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode,@LotNo=@LotCode;
    DECLARE @MaxLot int=0,@MaxHu int=0;
    IF OBJECT_ID(N''MES.FVN_ComponentLot'',N''U'') IS NOT NULL
        SELECT @MaxLot=ISNULL(MAX(TemNo),0) FROM MES.FVN_ComponentLot WHERE LotNo=@LotCode;
    /* Escape ký tự đặc biệt của LIKE trong mã lô (\ % _ [) để LIKE khớp đúng chuỗi. */
    DECLARE @esc nvarchar(300)=REPLACE(REPLACE(REPLACE(REPLACE(@LotCode,N''\'',N''\\''),N''%'',N''\%''),N''_'',N''\_''),N''['',N''\['');
    /* Mọi tiền tố đọc được (mới + alias cũ) của loại tem theo mã lô: FVN|,FVN1|,FVNFG|,FVNWIP|... (không tính FVN2|). */
    SELECT @MaxHu=ISNULL(MAX(TRY_CONVERT(int,SUBSTRING(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+2,20))),0)
    FROM dbo.FVN_QrPrefix p
    JOIN MES.FVN_HandlingUnit h
      ON h.QrPayload LIKE p.Prefix+@esc+N''|%'' ESCAPE N''\''                              /* 354: lọc thô, dùng được index */
     AND LEFT(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+1)=p.Prefix+@LotCode+N''|''         /* giữ phép so sánh chính xác cũ */
    WHERE p.Kind<>''PALLET_PROCESS'' AND p.Prefix LIKE N''%|'';
    SET @TemNo=CASE WHEN @MaxLot>@MaxHu THEN @MaxLot ELSE @MaxHu END+1;
END;';
    /* Proc chưa có (Msg 208): tạo thẳng bằng thân đầy đủ, không dùng stub rỗng. */
    IF @IsNew=1 SET @Sql=STUFF(@Sql,CHARINDEX(N'ALTER PROCEDURE',@Sql),5,N'CREATE');
    EXEC sys.sp_executesql @Sql;
    IF @IsNew=1 AND DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
        GRANT EXECUTE ON OBJECT::MES.usp_FVN_Tem_NextTemNo TO MES_Operator;
    IF CHARINDEX(N'/* 354: lọc thô',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P')),N''))=0
        THROW 65503,N'354 chưa vá được usp_FVN_Tem_NextTemNo; KHÔNG ghi sổ migration.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('354A',N'Tem_NextTemNo sargable pre-filter');
    PRINT N'354 đã áp dụng.';
END
GO
