/* 423 (E3) - Tem nguồn phải PRINTED trước mọi nhánh nhận (FULL/FINAL/PARTIAL).
   Thứ tự: 384 -> 414 -> 423. Nếu định nghĩa bị ghi đè: chạy lại 414 rồi 423. Chạy lại được. Rollback: Rollback/423_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67150,N'Migration 423 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='414') THROW 67151,N'Cần migration 414.',1;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P'));
IF @Def IS NULL OR CHARINDEX(N'RemainderTemNo',@Def)=0 THROW 67152,N'Proc nhận hàng thiếu bản vá 414: chạy lại 414 trước.',1;
IF CHARINDEX(N'423_BEGIN',@Def)=0
BEGIN
    DECLARE @Anchor nvarchar(50)=N'IF @RemainingAfter=0';
    DECLARE @a int=CHARINDEX(@Anchor,@Def);
    IF @a=0 OR CHARINDEX(@Anchor,@Def,@a+1)>0 OR CHARINDEX(N'@Qr=c.QrPayload',@Def)=0 OR CHARINDEX(N'@SourceHuId=c.HandlingUnitId',@Def)=0
        THROW 67153,N'Định nghĩa khác bản 384+414; dừng, so sánh thủ công.',1;
    SET @Def=STUFF(@Def,@a,0,N'/* 423_BEGIN */
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                  WHERE LabelSubjectType=''HU'' AND LabelSubjectId=@SourceHuId AND QrPayloadSnapshot=@Qr AND PrintStatus=''PRINTED'')
        THROW 63131,N''Tem nguồn chưa được xác nhận PRINTED; in và xác nhận tem trước khi nhận hàng.'',1;
    /* 423_END */
    ');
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
IF CHARINDEX(N'423_BEGIN',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')))=0
    THROW 67155,N'423 chưa vá được proc; không ghi sổ.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='423')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('423',N'Receipt requires PRINTED source tem');
GO
