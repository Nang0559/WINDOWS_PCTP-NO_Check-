/* 353 - Tem thùng sản xuất (thành phẩm / bán thành phẩm) theo khuôn <tiền tố>|<mã lô>|<STT>.
   Trước đây ProductionOutput_PackageBuild tạo HU rỗng qua usp_FVN_HandlingUnit_Create nên luôn là FVN-HU:<GUID>.
   - HandlingUnit_Create nhận thêm @MaterialLotId (tùy chọn). LOT loại FG / WIP VÀ công tắc loại đó đang bật => QR mới.
   - Công tắc tắt, hoặc không truyền @MaterialLotId => giữ nguyên hành vi cũ.
   Không đổi dữ liệu, không bật công tắc. Cần 352. SQL Server 2016 RTM. Rollback: Rollback/353_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65300,N'Migration 353 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='352') THROW 65301,N'Cần migration 352 trước 353.',1;
GO
IF OBJECT_ID(N'MES.FVN_QrWriter353Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrWriter353Backup(ModuleName sysname NOT NULL PRIMARY KEY, DefinitionBefore nvarchar(max) NOT NULL);
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='353')
    PRINT N'353 đã chạy, bỏ qua.';
ELSE
BEGIN
    DECLARE @c nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P')),
            @b nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P'));
    DECLARE @c1 nvarchar(200)=N'@QrPayload nvarchar(120) OUTPUT',
            @c2 nvarchar(200)=N'SET @QrPayload=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);',
            @b1 nvarchar(200)=N'@HandlingUnitType=''BOX'',@CreatedBy=@ActorCode,';

    /* Mỗi đoạn phải xuất hiện đúng một lần, nếu không thì dừng và không sửa gì. */
    IF @c IS NULL OR @b IS NULL THROW 65302,N'Thiếu HandlingUnit_Create hoặc ProductionOutput_PackageBuild.',1;
    IF (DATALENGTH(@c)-DATALENGTH(REPLACE(@c,@c1,N'')))<>DATALENGTH(@c1)
       OR (DATALENGTH(@c)-DATALENGTH(REPLACE(@c,@c2,N'')))<>DATALENGTH(@c2)
        THROW 65303,N'HandlingUnit_Create khác bản dự kiến, chưa sửa gì.',1;
    IF (DATALENGTH(@b)-DATALENGTH(REPLACE(@b,@b1,N'')))<>DATALENGTH(@b1)
        THROW 65304,N'ProductionOutput_PackageBuild khác bản dự kiến, chưa sửa gì.',1;

    DECLARE @cBefore nvarchar(max)=@c, @bBefore nvarchar(max)=@b;
    SET @c=REPLACE(@c,@c1,@c1+N', @MaterialLotId bigint=NULL');
    SET @c=REPLACE(@c,@c2,@c2+N'
    IF @MaterialLotId IS NOT NULL
    BEGIN
        DECLARE @Lot353 nvarchar(120),@Kind353 varchar(20),@Tem353 int,@Qr353 nvarchar(120);
        SELECT @Lot353=LotNo,@Kind353=CASE LotType WHEN ''FG'' THEN ''FG'' WHEN ''WIP'' THEN ''WIP'' END
        FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId AND SiteCode=@SiteCode;
        IF EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind=@Kind353 AND IsLegacy=0 AND IsEmitted=1)
        BEGIN
            IF @@TRANCOUNT=0 THROW 65310,N''Cấp số tem phải chạy trong giao dịch.'',1;
            EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@Lot353,@TemNo=@Tem353 OUTPUT;
            SET @Qr353=MES.ufn_FVN_BuildTemQr(@Kind353,@Lot353,@Tem353);
            IF @Qr353 IS NULL THROW 65311,N''Mã lô không dựng được QR tem (rỗng hoặc có ký tự |).'',1;
            SET @QrPayload=@Qr353;
        END;
    END;');
    SET @b=REPLACE(@b,@b1,@b1+N'@MaterialLotId=@MaterialLotId,');

    /* CREATE -> ALTER, chỉ trong phần đầu (trước tên thủ tục). */
    DECLARE @h int=CHARINDEX(N'MES.USP_FVN_',UPPER(@c)), @p int;
    SET @p=CHARINDEX(N'CREATE',UPPER(LEFT(@c,@h))); IF @p>0 SET @c=STUFF(@c,@p,6,N'ALTER');
    SET @h=CHARINDEX(N'MES.USP_FVN_',UPPER(@b));
    SET @p=CHARINDEX(N'CREATE',UPPER(LEFT(@b,@h))); IF @p>0 SET @b=STUFF(@b,@p,6,N'ALTER');

    BEGIN TRANSACTION;
        INSERT MES.FVN_QrWriter353Backup(ModuleName,DefinitionBefore)
        VALUES(N'MES.usp_FVN_HandlingUnit_Create',@cBefore),(N'MES.usp_FVN_ProductionOutput_PackageBuild',@bBefore);
        EXEC sys.sp_executesql @c;
        EXEC sys.sp_executesql @b;
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('353',N'Production carton tem: prefix|lot|seq for FG and WIP');
    COMMIT TRANSACTION;
END;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='353';
GO
