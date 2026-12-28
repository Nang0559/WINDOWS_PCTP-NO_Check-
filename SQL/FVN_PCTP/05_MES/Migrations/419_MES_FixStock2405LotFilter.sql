/* 419 (H-05) - Fix dynamic SQL LOT filter in Usp_Qrcode_Update_Stock2405. Chạy lại được. CHƯA CHẠY: thử trên bản sao. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68500,N'Migration 419 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='202') THROW 68501,N'Cần migration 202.',1;
BEGIN TRY
BEGIN TRANSACTION;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.Usp_Qrcode_Update_Stock2405',N'P')),@p int,@q int;
IF @Def IS NULL THROW 68502,N'Thiếu dbo.Usp_Qrcode_Update_Stock2405.',1;
IF CHARINDEX(N'ISNULL(LOT, ) <>',@Def)>0
BEGIN
    SET @Def=REPLACE(@Def,N'ISNULL(LOT, ) <>',N'ISNULL(LOT, '''''''') <> ''''''''');
    SET @p=CHARINDEX(N'CREATE',@Def);
    WHILE @p>0
    BEGIN
        SET @q=@p+6;
        WHILE SUBSTRING(@Def,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
        IF SUBSTRING(@Def,@q,4)=N'PROC' BREAK;
        SET @p=CHARINDEX(N'CREATE',@Def,@p+6);
    END;
    IF @p=0 THROW 68503,N'Không tìm thấy CREATE PROC.',1;
    SET @Def=STUFF(@Def,@p,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END
ELSE IF CHARINDEX(N'ISNULL(LOT, '''''''') <> ''''''''',@Def)=0
    THROW 68504,N'Định nghĩa trên DB khác repo; so sánh thủ công.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='419')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('419',N'Fix dynamic SQL LOT filter in Usp_Qrcode_Update_Stock2405');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
