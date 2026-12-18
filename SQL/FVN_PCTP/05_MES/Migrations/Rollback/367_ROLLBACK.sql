/* Rollback 367: trả điều kiện cùng LOT của usp_FVN_FgManualCombine về dạng 366 (so với số trong thùng trước tách). */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 64710,N'Rollback 367 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367') RETURN;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a nvarchar(max), @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgManualCombine'));
IF @d IS NULL THROW 64711,N'Thiếu MES.usp_FVN_FgManualCombine.',1;
SET @a=N'AND s.TakeQty>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';';
IF CHARINDEX(@a,@d)=0 THROW 64712,N'Không khớp điều kiện của migration 367.',1;
SET @d=REPLACE(@d,@a,N'AND s.Eff>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='367';
COMMIT TRANSACTION;
