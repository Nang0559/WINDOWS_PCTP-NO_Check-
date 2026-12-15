/* Rollback 317: gỡ đúng khối /* 317 */ ... /* /317 */ khỏi usp_FVN_Delivery_ScanMultiLotHandlingUnit. Không đụng thay đổi khác của 312/314. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63210,N'Chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')),@s int,@e int,@Hdr int;
    SET @s=CHARINDEX(N'/* 317 */',@Def);
    SET @e=CHARINDEX(N'/* /317 */',@Def);
    IF @s>0 AND @e>@s
    BEGIN
        SET @e=@e+LEN(N'/* /317 */');
        SET @Def=STUFF(@Def,@s,@e-@s,N'');
        SET @Hdr=PATINDEX(N'%CREATE%PROC%',LEFT(@Def,400));
        IF @Hdr>0 SET @Def=STUFF(@Def,@Hdr,6,N'ALTER');
        ELSE IF PATINDEX(N'%ALTER%PROC%',LEFT(@Def,400))=0 THROW 63211,N'Không xác định được CREATE/ALTER PROCEDURE.',1;
        EXEC sys.sp_executesql @Def;
    END
    ELSE IF @s>0 THROW 63212,N'Khối 317 không đủ dấu mở / đóng; xử lý thủ công.',1;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='317';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
