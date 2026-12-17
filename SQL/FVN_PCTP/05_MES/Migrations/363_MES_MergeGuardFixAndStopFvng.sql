/* 363: (1) 362 chặn nhầm ghép nhiều thùng khi có 2 thùng trùng LOT. Chỉ chặn khi MỌI thùng cùng một LOT.
        (2) Ngừng tạo tem ghép linh kiện FVNG| mới; tem cũ vẫn đọc, xuất, hủy được. Sau 362. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63970,N'Migration 363 chỉ chạy trên FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='362') THROW 63971,N'Chạy migration 362 trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='363') RETURN;
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P'));
DECLARE @a int=CHARINDEX(N'IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE''',@def);
DECLARE @b int=CHARINDEX(N'THROW 63962',@def);
IF @a=0 OR @b<=@a THROW 63972,N'Không tìm thấy điều kiện của 362; chưa sửa gì.',1;
SET @def=STUFF(@def,@a,@b-@a,N'IF (SELECT COUNT(DISTINCT MaterialLotId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE'')<2
        ');
SET @def=N'ALTER '+SUBSTRING(@def,CHARINDEX(N'PROCEDURE',@def),LEN(@def));
BEGIN TRAN;
EXEC sys.sp_executesql @def;
EXEC(N'CREATE TRIGGER MES.TR_FVN_ComponentLotCombine_Retired ON MES.FVN_ComponentLotCombine AFTER INSERT AS
BEGIN
    IF EXISTS(SELECT 1 FROM inserted) THROW 63973,N''Tem ghép FVNG| đã ngừng dùng. Hãy dùng GHÉP BÙ THÙNG (FIFO).'',1;
END');
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('363',N'Fix merge guard, stop new FVNG tags');
COMMIT;
GO
