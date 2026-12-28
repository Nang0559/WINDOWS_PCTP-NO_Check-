/* Rollback 423: gỡ đúng khối 423_BEGIN..423_END, giữ nguyên bản vá 414. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67156,N'Rollback 423 chỉ chạy trong FVN_PCTP.',1;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P'));
DECLARE @b int=CHARINDEX(N'/* 423_BEGIN */',@Def),@e int=CHARINDEX(N'/* 423_END */',@Def);
IF @b>0 AND @e>@b
BEGIN
    SET @Def=STUFF(@Def,@b,@e+LEN(N'/* 423_END */')-@b,N'');
    DECLARE @p int=1,@q int,@Found int=0;
    WHILE @Found=0
    BEGIN
        SET @p=CHARINDEX(N'CREATE',UPPER(@Def),@p);
        IF @p=0 THROW 67154,N'Không tìm thấy CREATE PROCEDURE.',1;
        SET @q=@p+6;
        WHILE SUBSTRING(@Def,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
        IF UPPER(SUBSTRING(@Def,@q,4))=N'PROC' SET @Found=@p; ELSE SET @p+=6;
    END;
    SET @Def=STUFF(@Def,@Found,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='423';
GO
