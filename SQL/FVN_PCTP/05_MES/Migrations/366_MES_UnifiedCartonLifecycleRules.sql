/*
 Migration 366: thống nhất quy tắc ghép thùng thủ công FG.
 - Ghép cùng LOT chỉ khi từng phần thùng đưa vào ghép nhỏ hơn quy cách.
 - Mọi thùng ghép phải có quy cách đóng gói; tổng thùng kết quả không vượt quy cách.
 - FIFO thủ công là điều kiện bắt buộc, không còn chỉ cảnh báo.
 - Vá có neo OBJECT_DEFINITION; không khớp thì dừng. Chạy thử DB57 trước khi promote.
 Cần migrations 305 và 365.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64600,N'Migration 366 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='366') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='305')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='365')
    THROW 64601,N'Cần chạy migrations 305 và 365 trước.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a nvarchar(max), @b int, @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgManualCombine'));
IF @d IS NULL THROW 64602,N'Thiếu MES.usp_FVN_FgManualCombine.',1;

SET @a=N'WHEN @Target IS NULL THEN N''Mã hàng chưa khai quy cách đóng gói: bỏ chọn mặc định và nhập số lượng.''';
IF CHARINDEX(@a,@d)=0 THROW 64603,N'Không khớp nhánh kiểm quy cách trong usp_FVN_FgManualCombine.',1;
SET @d=REPLACE(@d,@a,N'WHEN @Pack IS NULL THEN N''Mã hàng chưa khai quy cách đóng gói nên không thể ghép.'''+CHAR(13)+CHAR(10)+N'            '+@a);

SET @a=N'IF @Lots<2 SET @Problem=N''Phiếu ghép cần ít nhất 2 LOT khác nhau (một LOT thì dùng Tách LOT).'';';
IF CHARINDEX(@a,@d)=0 THROW 64604,N'Không khớp điều kiện số LOT trong usp_FVN_FgManualCombine.',1;
SET @d=REPLACE(@d,@a,
 N'IF (SELECT COUNT(*) FROM #S WHERE TakeQty>0)<2 SET @Problem=N''Ghép cần ít nhất hai thùng.'';'+CHAR(13)+CHAR(10)
 +N'            IF @Problem IS NULL AND EXISTS(SELECT 1 FROM #S s WHERE s.TakeQty>0'+CHAR(13)+CHAR(10)
 +N'                AND EXISTS(SELECT 1 FROM #S x WHERE x.MaterialLotId=s.MaterialLotId AND x.HandlingUnitId<>s.HandlingUnitId)'+CHAR(13)+CHAR(10)
 +N'                AND s.Eff>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';');

SET @a=N'/* FIFO toàn kho: còn tồn rảnh của LOT cũ hơn LOT mới nhất đang lấy => chỉ cảnh báo. */';
IF CHARINDEX(@a,@d)=0 THROW 64605,N'Không khớp comment FIFO trong usp_FVN_FgManualCombine.',1;
SET @d=REPLACE(@d,@a,N'/* FIFO toàn kho: còn tồn rảnh ở LOT cũ hơn thì không được lấy LOT mới. */');
SET @a=N'ORDER BY q.FifoKey,q.LotNo'+CHAR(13)+CHAR(10)+N'                FOR XML PATH(N''''),TYPE).value(''.'',''nvarchar(max)''),1,2,N''''),2000);';
IF CHARINDEX(@a,@d)=0
BEGIN
 SET @a=REPLACE(@a,CHAR(13)+CHAR(10),CHAR(10));
 IF CHARINDEX(@a,@d)=0 THROW 64606,N'Không khớp phần kết thúc truy vấn FIFO trong usp_FVN_FgManualCombine.',1;
END;
SET @d=REPLACE(@d,@a,@a+CHAR(13)+CHAR(10)+N'            IF @Warn IS NOT NULL SET @Problem=N''Vi phạm FIFO: còn tồn ở LOT cũ hơn; phải lấy LOT cũ trước.'';');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('366',N'Unified carton lifecycle: same-lot partial merge, pack cap and strict manual FIFO');
COMMIT TRANSACTION;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='366';
GO
