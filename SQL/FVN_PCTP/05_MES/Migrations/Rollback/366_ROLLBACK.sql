/*
 Rollback 366: chỉ chạy nếu chưa phát sinh ghép cùng LOT theo quy tắc mới.
 Khôi phục điều kiện ghép >=2 LOT và FIFO cảnh báo như trước.
*/
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 64650,N'Rollback 366 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='366') RETURN;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a nvarchar(max), @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgManualCombine'));
IF @d IS NULL THROW 64651,N'Thiếu MES.usp_FVN_FgManualCombine.',1;
SET @a=N'WHEN @Pack IS NULL THEN N''Mã hàng chưa khai quy cách đóng gói nên không thể ghép.''' + CHAR(13)+CHAR(10)
 + N'            WHEN @Target IS NULL THEN N''Mã hàng chưa khai quy cách đóng gói: bỏ chọn mặc định và nhập số lượng.'''
IF CHARINDEX(@a,@d)=0 THROW 64652,N'Không khớp nhánh kiểm quy cách mới.',1;
SET @d=REPLACE(@d,@a,N'WHEN @Target IS NULL THEN N''Mã hàng chưa khai quy cách đóng gói: bỏ chọn mặc định và nhập số lượng.''');
SET @a=N'IF (SELECT COUNT(*) FROM #S WHERE TakeQty>0)<2 SET @Problem=N''Ghép cần ít nhất hai thùng.'';'+CHAR(13)+CHAR(10)
 + N'            IF @Problem IS NULL AND EXISTS(SELECT 1 FROM #S s WHERE s.TakeQty>0'+CHAR(13)+CHAR(10)
 + N'                AND EXISTS(SELECT 1 FROM #S x WHERE x.MaterialLotId=s.MaterialLotId AND x.HandlingUnitId<>s.HandlingUnitId)'+CHAR(13)+CHAR(10)
 + N'                AND s.Eff>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';';
IF CHARINDEX(@a,@d)=0
BEGIN
 SET @a=REPLACE(@a,CHAR(13)+CHAR(10),CHAR(10));
 IF CHARINDEX(@a,@d)=0 THROW 64653,N'Không khớp điều kiện số thùng mới.',1;
END;
SET @d=REPLACE(@d,@a,N'IF @Lots<2 SET @Problem=N''Phiếu ghép cần ít nhất 2 LOT khác nhau (một LOT thì dùng Tách LOT).'';');
SET @a=N'/* FIFO toàn kho: còn tồn rảnh ở LOT cũ hơn thì không được lấy LOT mới. */';
IF CHARINDEX(@a,@d)=0 THROW 64654,N'Không khớp comment FIFO mới.',1;
SET @d=REPLACE(@d,@a,N'/* FIFO toàn kho: còn tồn rảnh của LOT cũ hơn LOT mới nhất đang lấy => chỉ cảnh báo. */');
SET @a=N'            IF @Warn IS NOT NULL SET @Problem=N''Vi phạm FIFO: còn tồn ở LOT cũ hơn; phải lấy LOT cũ trước.'';';
IF CHARINDEX(@a,@d)=0 THROW 64655,N'Không khớp cổng FIFO mới.',1;
SET @d=REPLACE(@d,@a,N'');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400)); IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='366';
COMMIT TRANSACTION;
GO
