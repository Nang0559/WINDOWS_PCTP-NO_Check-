/* Rollback 354: trả usp_FVN_Tem_NextTemNo về bản 349 (cùng kết quả, chỉ chậm hơn). Không mất dữ liệu. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65510,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A') THROW 65511,N'354A chưa được áp dụng.',1;
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='354A')
BEGIN
EXEC(N'
ALTER PROCEDURE MES.usp_FVN_Tem_NextTemNo
    @SiteCode nvarchar(30), @LotCode nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    /* Cùng khóa với 234 để mọi đường cấp số loại trừ nhau. */
    EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode,@LotNo=@LotCode;
    DECLARE @MaxLot int=0,@MaxHu int=0;
    IF OBJECT_ID(N''MES.FVN_ComponentLot'',N''U'') IS NOT NULL
        SELECT @MaxLot=ISNULL(MAX(TemNo),0) FROM MES.FVN_ComponentLot WHERE LotNo=@LotCode;
    /* Mọi tiền tố đọc được (mới + alias cũ) của loại tem theo mã lô: FVN|,FVN1|,FVNFG|,FVNWIP|... (không tính FVN2|). */
    SELECT @MaxHu=ISNULL(MAX(TRY_CONVERT(int,SUBSTRING(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+2,20))),0)
    FROM dbo.FVN_QrPrefix p
    JOIN MES.FVN_HandlingUnit h
      ON LEFT(h.QrPayload,LEN(p.Prefix)+LEN(@LotCode)+1)=p.Prefix+@LotCode+N''|''
    WHERE p.Kind<>''PALLET_PROCESS'' AND p.Prefix LIKE N''%|'';
    SET @TemNo=CASE WHEN @MaxLot>@MaxHu THEN @MaxLot ELSE @MaxHu END+1;
END;');
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='354A';
PRINT N'Đã rollback 354.';
END
GO
