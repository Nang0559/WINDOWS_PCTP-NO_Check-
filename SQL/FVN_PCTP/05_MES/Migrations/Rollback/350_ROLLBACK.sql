-- Hoàn tác 350: tắt tiền tố mới, gỡ phần vá khỏi 2 thủ tục, gỡ bộ cấp QR. Dừng nếu đã có HU mang QR/MergedLotCode do 350 tạo.
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65050,N'Chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE MergedLotCode IS NOT NULL
          OR QrPayload LIKE N'FVNFG|%' OR QrPayload LIKE N'FVNWIP|%' OR QrPayload LIKE N'FVN|%')
    THROW 65051,N'Đã có HU dùng tiền tố mới / mã lô ghép; không rollback tự động (QR đã in không được đổi).',1;
UPDATE dbo.FVN_QrPrefix SET IsEmitted=CASE WHEN IsLegacy=1 THEN 1 ELSE 0 END WHERE Kind IN('COMPONENT','FG','WIP');
GO
IF OBJECT_ID(N'dbo.usp_FVN_350_Unpatch',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_350_Unpatch AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_350_Unpatch @Proc sysname,@Old nvarchar(max),@New nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON; DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')),@pos int;
    IF CHARINDEX(@New,@def)=0 RETURN;
    SET @def=REPLACE(@def,@New,@Old);
    SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@def,400)));
    IF @pos=0 BEGIN SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@def,400))); SET @def=STUFF(@def,@pos,6,N'ALTER'); END;
    EXEC sys.sp_executesql @def;
END;
GO
DECLARE @o nvarchar(max),@n nvarchar(max);
SET @o=N'VALUES(@Uid,@Site,@ContainerCode,@QrPayload,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());';
SET @n=N'VALUES(@Uid,@Site,@ContainerCode,@QrPayload,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME(),@M350Merged);';
EXEC dbo.usp_FVN_350_Unpatch N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',@o,@n;
SET @o=N'CreatedBy,SealedBy,SealedAtUtc)'; SET @n=N'CreatedBy,SealedBy,SealedAtUtc,MergedLotCode)';
EXEC dbo.usp_FVN_350_Unpatch N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',@o,@n;
SET @o=N'SET @QrPayload=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);';
SET @n=N'DECLARE @M350Merged nvarchar(120),@M350Tem int; /* 350 */ EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@Site,@OperationId=@OperationId,@LotType=@LotType,@LotCode=COALESCE(@BusinessCode,@LotNo),@MergedLotCode=@M350Merged OUTPUT,@QrPayload=@QrPayload OUTPUT,@TemNo=@M350Tem OUTPUT; IF @QrPayload IS NULL SET @QrPayload=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);';
EXEC dbo.usp_FVN_350_Unpatch N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',@o,@n;
SET @o=N'SET @ReceivedQr=CONCAT(N''FVN-HU:'',CONVERT(nvarchar(36),@NewUid));';
SET @n=N'DECLARE @M350Merged nvarchar(120),@M350Tem int; /* 350 */ EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@Site,@OperationId=NULL,@LotType=''RAW'',@LotCode=@InternalLot,@MergedLotCode=@M350Merged OUTPUT,@QrPayload=@ReceivedQr OUTPUT,@TemNo=@M350Tem OUTPUT; IF @ReceivedQr IS NULL SET @ReceivedQr=CONCAT(N''FVN-HU:'',CONVERT(nvarchar(36),@NewUid));';
EXEC dbo.usp_FVN_350_Unpatch N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',@o,@n;
GO
DROP PROCEDURE dbo.usp_FVN_350_Unpatch;
IF OBJECT_ID(N'dbo.usp_FVN_QrPrefix_SetEmit',N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_QrPrefix_SetEmit;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AllocateQr',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_AllocateQr;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='350';
GO
