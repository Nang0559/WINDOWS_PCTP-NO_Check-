/* 413B - L2-11: chuỗi LOT trên tem giữ số lẻ. Vá có neo trên định nghĩa đang chạy. Chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68430,N'Migration 413B chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378')
    THROW 68446,N'Cần migration 378 (FVN v3 HU writers) trước 413B.',1;
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitLabel',N'V'));
DECLARE @old nvarchar(200)=N'CONVERT(nvarchar(20),CONVERT(bigint,c2.PackedQty))';
DECLARE @new nvarchar(200)=N'FORMAT(c2.PackedQty,N''0.######'',N''en-US'')';
IF @d IS NULL THROW 68440,N'Thiếu MES.vw_FVN_HandlingUnitLabel.',1;
IF CHARINDEX(@new,@d)=0
BEGIN
    IF CHARINDEX(@old,@d)=0 THROW 68441,N'View đang chạy không khớp đoạn cần vá; chưa sửa gì.',1;
    SET @d=REPLACE(@d,@old,@new);
    DECLARE @h int=PATINDEX(N'%CREATE%VIEW%',LEFT(@d,400));
    IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
    EXEC sys.sp_executesql @d;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413B')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('413B',N'HU label LOT chain keeps decimals');
GO
