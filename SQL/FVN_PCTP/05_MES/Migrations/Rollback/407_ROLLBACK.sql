/* Rollback 407: gỡ trigger chụp và nhánh FVN3RF/FVN3RW. Giữ bảng bản chụp và view (ứng dụng đang đọc view).
   Từ chối khi đã có HU mang QR tham chiếu FG/WIP. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload LIKE N'FVN3R[FW]|%')
    THROW 68176,N'Đã có HU FVN3RF/FVN3RW; không rollback được.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_CaptureContent',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HULabelPrint_CaptureContent;
DECLARE @Def nvarchar(max),@S int,@E int,@P int,@i int=1,@Name sysname,@Last nvarchar(100);
WHILE @i<=2
BEGIN
    SET @Name=CASE @i WHEN 1 THEN N'MES.ufn_FVN_QrV3Check' ELSE N'MES.ufn_FVN_QrV3Json' END;
    SET @Last=CASE @i WHEN 1 THEN N'END;' ELSE N'RETURN NULL;' END;
    SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name,N'FN'));
    SET @S=CHARINDEX(N'IF LEFT(@Qr,7) COLLATE',@Def);
    IF @S>0
    BEGIN
        SET @E=CASE @i WHEN 1 THEN CHARINDEX(N'RETURN 1;',@Def,@S) ELSE @S END;
        SET @E=CHARINDEX(@Last,@Def,@E)+LEN(@Last);
        SET @Def=STUFF(@Def,@S,@E-@S,N'');
        SET @P=CHARINDEX(N'CREATE',@Def);
        IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
        EXEC sys.sp_executesql @Def;
    END;
    SET @i+=1;
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='407';
COMMIT TRANSACTION;
GO
