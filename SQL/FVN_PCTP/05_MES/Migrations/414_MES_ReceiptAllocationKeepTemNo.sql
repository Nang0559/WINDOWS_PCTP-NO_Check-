/* 414 (A5) - Lưu TemNo trước/sau khi nhận PARTIAL vào bảng allocation. Cần 384. Chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67100,N'Migration 414 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384') THROW 67101,N'Cần migration 384.',1;
GO
IF COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SourceTemNo') IS NULL
    ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD SourceTemNo int NULL;
IF COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainderTemNo') IS NULL
    ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD RemainderTemNo int NULL;
GO
BEGIN TRANSACTION;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P'));
IF @Def IS NULL THROW 67102,N'Thiếu usp_FVN_ComponentLot_ReceiveHandlingUnit.',1;
IF CHARINDEX(N'RemainderTemNo',@Def)=0
BEGIN
    DECLARE @Cols nvarchar(200)=N'SplitMode,CreatedBy,RemainderHandlingUnitId)',
            @Vals nvarchar(200)=N'@SplitMode,@Actor,@RemainderHuId);';
    IF CHARINDEX(@Cols,@Def)=0 OR CHARINDEX(@Vals,@Def)=0 OR CHARINDEX(N'@NewTemNo',@Def)=0 OR CHARINDEX(N'@TemNo=c.TemNo',@Def)=0
        THROW 67103,N'Định nghĩa trên DB khác bản 384; dừng, so sánh thủ công.',1;
    SET @Def=REPLACE(@Def,@Cols,N'SplitMode,CreatedBy,RemainderHandlingUnitId,SourceTemNo,RemainderTemNo)');
    SET @Def=REPLACE(@Def,@Vals,N'@SplitMode,@Actor,@RemainderHuId,@TemNo,@NewTemNo);');

    /* CREATE PROCEDURE -> ALTER PROCEDURE */
    DECLARE @p int=1,@q int,@Found int=0;
    WHILE @Found=0
    BEGIN
        SET @p=CHARINDEX(N'CREATE',UPPER(@Def),@p);
        IF @p=0 THROW 67104,N'Không tìm thấy CREATE PROCEDURE.',1;
        SET @q=@p+6;
        WHILE SUBSTRING(@Def,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
        IF UPPER(SUBSTRING(@Def,@q,4))=N'PROC' SET @Found=@p; ELSE SET @p+=6;
    END;
    SET @Def=STUFF(@Def,@Found,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
COMMIT TRANSACTION;
GO
/* Không backfill: bảng allocation là append-only. Dòng cũ được suy TemNo khi đọc (ComponentDemandRepository). */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='414')
   AND CHARINDEX(N'RemainderTemNo',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N''))>0
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('414',N'Keep TemNo in receipt HU allocation');
GO
