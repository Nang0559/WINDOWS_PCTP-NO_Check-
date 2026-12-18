/*
 Migration 367: ghép thủ công FG kiểm "thùng lẻ cùng LOT" theo phần THỰC SỰ đưa vào ghép (TakeQty), không theo số trong thùng trước tách.
 Lý do: ghép luôn tách thùng trước (thùng nguồn của chứng từ ghép là HU sau tách), nên lấy 20 từ thùng 50 rồi ghép với thùng lẻ 30 cùng LOT
 là hợp lệ; tổng thùng kết quả vẫn bị chặn bởi quy cách (@Target <= @Pack). usp_FVN_HandlingUnitOperation_Post (362/365) không đổi.
 Vá có neo trên OBJECT_DEFINITION; không khớp thì dừng, không sửa gì. Cần migration 366. Chạy thử DB57 trước khi promote.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64700,N'Migration 367 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='366') THROW 64701,N'Cần chạy migration 366 trước.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a nvarchar(max), @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgManualCombine'));
IF @d IS NULL THROW 64702,N'Thiếu MES.usp_FVN_FgManualCombine.',1;
SET @a=N'AND s.Eff>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';';
IF CHARINDEX(@a,@d)=0 THROW 64703,N'Không khớp điều kiện cùng LOT của migration 366 trong usp_FVN_FgManualCombine.',1;
SET @d=REPLACE(@d,@a,N'AND s.TakeQty>=@Pack) SET @Problem=N''Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng phải nhỏ hơn quy cách.'';');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('367',N'Manual combine: same-lot partial rule uses TakeQty after split');
COMMIT TRANSACTION;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367';
GO
