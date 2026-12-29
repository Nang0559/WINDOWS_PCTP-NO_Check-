/* Hoàn tác 435: trả lại câu THROW gốc của 329. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67180,N'Chỉ chạy trong FVN_PCTP.',1;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR'));
DECLARE @a int=CHARINDEX(N'/* 435_BEGIN */',@Def),@z int=CHARINDEX(N'/* 435_END */',@Def);
IF @a>0 AND @z>@a
BEGIN
    SET @Def=STUFF(@Def,@a,@z+LEN(N'/* 435_END */')-@a,N'THROW 62910,N''PO chưa phát hành, đã đóng hoặc đã hủy; không được ghi nhận thêm receipt mới.'',1;');
    DECLARE @p int=1,@q int,@Found int=0;
    WHILE @Found=0
    BEGIN
        SET @p=CHARINDEX(N'CREATE',UPPER(@Def),@p);
        IF @p=0 THROW 67183,N'Không tìm thấy CREATE TRIGGER.',1;
        SET @q=@p+6;
        WHILE SUBSTRING(@Def,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
        IF UPPER(SUBSTRING(@Def,@q,4))=N'TRIG' SET @Found=@p; ELSE SET @p+=6;
    END;
    SET @Def=STUFF(@Def,@Found,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='435';
GO
