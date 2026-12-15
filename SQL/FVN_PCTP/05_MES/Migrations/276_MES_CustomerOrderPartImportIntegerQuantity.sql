/*
 Migration 276: import đơn khách chỉ tạo request CORQ khi Slgiao là số NGUYÊN dương (tiếp theo 275).

 Vấn đề: MES.usp_FVN_CustomerOrderPartRequest_Import chỉ kiểm Qty IS NULL OR Qty<=0 (INVALID_ROW). Dòng đơn có Slgiao lẻ (vd 10.5)
 vẫn tạo request với RequestedQty lẻ. Sau 275 (xuất chỉ nhận số nguyên) request đó không bao giờ xuất đủ: phần 0.5 cuối không xuất được.

 Sửa: patch procedure import bằng thay thế văn bản chính xác (đúng 1 lần, nếu không THROW) trên OBJECT_DEFINITION, cùng cách 270/273/275:
   Qty<=0  ->  Qty<=0 OR Qty<>FLOOR(Qty)   (cả cột ResultCode và cột Message; dòng lẻ thành INVALID_ROW, bị GIỮ theo 273).
 Không sửa request đã có: batch cuối liệt kê request còn mở có RequestedQty lẻ để xử lý tay (hủy / tạo lại).
 Không đổi bảng / dữ liệu. Re-runnable (có marker). Cần 273 (import hold) và 275. THROW 63500-63507.
 Rollback: Rollback/276_ROLLBACK.sql. Chưa chạy trên SQL Server; viết từ đọc code.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63500,N'Migration 276 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275')
 THROW 63501,N'Cần áp dụng migration 275 trước migration 276.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P') IS NULL
 THROW 63502,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Import.',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_CustomerOrderPartRequest_Import';
DECLARE @Marker nvarchar(100)=N'Qty<>FLOOR(Qty)';
DECLARE @Old1 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN ''INVALID_ROW''';
DECLARE @New1 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR Qty<>FLOOR(Qty) OR OrderNo IS NULL THEN ''INVALID_ROW''';
DECLARE @Old2 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN N''Thiếu số đơn hoặc Slgiao không hợp lệ.''';
DECLARE @New2 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR Qty<>FLOOR(Qty) OR OrderNo IS NULL THEN N''Thiếu số đơn hoặc Slgiao không hợp lệ (phải là số nguyên dương).''';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@n int,@AtA int,@AtC int,@Msg nvarchar(2048);

SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF @Def IS NULL THROW 63503,N'Migration 276: không đọc được định nghĩa procedure import.',1;

IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)>0
 PRINT N'Migration 276: procedure đã ở trạng thái đích, bỏ qua patch.';
ELSE
BEGIN
 DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='276';   /* sổ ghi nhầm từ lần chạy lỗi trước */

 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old1 COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Old1);
 IF @n<>1 BEGIN SET @Msg=CONCAT(N'Migration 276: đoạn ResultCode xuất hiện ',@n,N' lần (cần đúng 1); định nghĩa đã đổi, cần xem tay.'); THROW 63504,@Msg,1; END;
 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old2 COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Old2);
 IF @n<>1 BEGIN SET @Msg=CONCAT(N'Migration 276: đoạn Message xuất hiện ',@n,N' lần (cần đúng 1); định nghĩa đã đổi, cần xem tay.'); THROW 63505,@Msg,1; END;

 SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old1 COLLATE Latin1_General_100_BIN2,@New1);
 SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old2 COLLATE Latin1_General_100_BIN2,@New2);

 /* OBJECT_DEFINITION trả về văn bản CREATE hoặc ALTER cuối cùng; đổi tiêu đề thành ALTER (giống 270/275). */
 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@Def);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@Def);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @Def=STUFF(@Def,@AtC,6,N'ALTER');
 ELSE THROW 63506,N'Migration 276: không nhận ra đầu CREATE/ALTER của procedure import.',1;

 EXEC sys.sp_executesql @Def;
 IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  THROW 63507,N'Migration 276: patch không có hiệu lực.',1;
END
GO
IF CHARINDEX(N'Qty<>FLOOR(Qty)' COLLATE Latin1_General_100_BIN2,
   OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P')) COLLATE Latin1_General_100_BIN2)>0
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='276')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('276',N'CORQ import: Slgiao must be a positive integer (matches 275)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='276';
SELECT CASE WHEN CHARINDEX(N'Qty<>FLOOR(Qty)' COLLATE Latin1_General_100_BIN2,
         OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P')) COLLATE Latin1_General_100_BIN2)>0
       THEN N'PATCHED' ELSE N'NOT PATCHED' END AS ImportProcState;
/* Request còn mở nhưng RequestedQty lẻ: không tự sửa, xử lý tay (hủy rồi import lại sau khi sửa đơn). */
SELECT RequestId,RequestNo,SiteCode,CustomerNo,OrderNo,PartNo,RequestedQty,Status
FROM MES.FVN_CustomerOrderPartRequest
WHERE RequestedQty<>FLOOR(RequestedQty) AND Status IN('REQUESTED','PARTIAL')
ORDER BY RequestId;
GO
