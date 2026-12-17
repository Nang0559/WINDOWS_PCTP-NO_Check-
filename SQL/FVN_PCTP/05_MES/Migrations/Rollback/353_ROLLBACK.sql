-- Hoàn tác 353: khôi phục hai thủ tục. Tem FVNFG| / FVNWIP| đã in vẫn đọc được (reader không đổi).
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65350,N'Chỉ chạy trong FVN_PCTP.',1;
DECLARE @d nvarchar(max),@p int,@h int,@i int=1,@n sysname;
BEGIN TRANSACTION;
WHILE @i<=2
BEGIN
    SET @n=CASE @i WHEN 1 THEN N'MES.usp_FVN_ProductionOutput_PackageBuild' ELSE N'MES.usp_FVN_HandlingUnit_Create' END;
    SET @d=NULL;
    SELECT @d=DefinitionBefore FROM MES.FVN_QrWriter353Backup WHERE ModuleName=@n;
    IF @d IS NULL THROW 65351,N'Không có bản sao lưu 353.',1;
    SET @h=CHARINDEX(N'MES.USP_FVN_',UPPER(@d));
    SET @p=CHARINDEX(N'CREATE',UPPER(LEFT(@d,@h))); IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
    EXEC sys.sp_executesql @d;
    SET @i+=1;
END;
DELETE MES.FVN_QrWriter353Backup;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='353';
COMMIT TRANSACTION;
GO
