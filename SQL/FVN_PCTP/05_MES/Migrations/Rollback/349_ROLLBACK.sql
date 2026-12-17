-- Hoàn tác 349. Chỉ chạy khi chưa có HU nào dùng MergedLotCode (nếu có, dừng).
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64950,N'Chỉ chạy trong FVN_PCTP.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'MergedLotCode') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE MergedLotCode IS NOT NULL)
    THROW 64951,N'Đã có HU mang MergedLotCode; không rollback tự động.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_NextTemNo',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo @SiteCode nvarchar(30), @LotNo nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode,@LotNo=@LotNo;
    DECLARE @Prefix nvarchar(140)=N'FVN1|'+@LotNo+N'|',@Pattern nvarchar(400),@MaxLot int,@MaxHu int;
    SET @Pattern=REPLACE(REPLACE(REPLACE(REPLACE(@Prefix,N'\',N'\\'),N'%',N'\%'),N'_',N'\_'),N'[',N'\[')+N'%';
    SELECT @MaxLot=ISNULL(MAX(TemNo),0) FROM MES.FVN_ComponentLot WHERE LotNo=@LotNo;
    SELECT @MaxHu=ISNULL(MAX(TRY_CONVERT(int,SUBSTRING(h.QrPayload,LEN(@Prefix)+1,20))),0)
      FROM MES.FVN_HandlingUnit h WHERE h.QrPayload LIKE @Pattern ESCAPE N'\' AND LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
    SET @TemNo=CASE WHEN @MaxLot>@MaxHu THEN @MaxLot ELSE @MaxHu END+1;
END;
GO
IF OBJECT_ID(N'MES.ufn_FVN_BuildTemQr',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_BuildTemQr;
IF OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Tem_NextTemNo;
IF OBJECT_ID(N'MES.usp_FVN_MergedLot_Issue',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_MergedLot_Issue;
IF OBJECT_ID(N'MES.tr_FVN_MaterialLot_NoMergedPrefix',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_MaterialLot_NoMergedPrefix;
IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HandlingUnit_MergedLot') ALTER TABLE MES.FVN_HandlingUnit DROP CONSTRAINT FK_FVN_HandlingUnit_MergedLot;
IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HandlingUnit_MergedLot') DROP INDEX IX_FVN_HandlingUnit_MergedLot ON MES.FVN_HandlingUnit;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'MergedLotCode') IS NOT NULL ALTER TABLE MES.FVN_HandlingUnit DROP COLUMN MergedLotCode;
IF OBJECT_ID(N'MES.FVN_MergedLot',N'U') IS NOT NULL DROP TABLE MES.FVN_MergedLot;
IF OBJECT_ID(N'MES.FVN_MergedLotSeq',N'U') IS NOT NULL DROP TABLE MES.FVN_MergedLotSeq;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='349';
GO
