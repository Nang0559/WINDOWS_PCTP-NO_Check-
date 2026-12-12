/*
 Migration 275: xuất CORQ chỉ nhận số lượng NGUYÊN (khớp giới hạn chiếu slot của migration 270).

 Vấn đề: 270 chiếu slot khi NHẬN (PART -> FG) vào dbo.FVN_SlotLot.Quantity (int) và THROW 63012 nếu số lượng có phần lẻ.
 Nhưng bước XUẤT (MES.usp_FVN_CustomerOrderPartRequest_Issue) không chiếu slot (PART AVAILABLE -> PART BLOCKED cùng location)
 nên vẫn nhận số lẻ. Hàng đã xuất lẻ sẽ không nhận được vào FG (63012), chỉ còn đường trả về PART (269) rồi xuất lại.

 Sửa: patch MES.usp_FVN_CustomerOrderPartRequest_Issue bằng thay thế văn bản chính xác một lần trên OBJECT_DEFINITION
 (cùng cách 270/273, không ghi đè các patch trước): thêm kiểm tra @Quantity phải là số nguyên, THROW 63400.
 Tiêu đề CREATE/ALTER xử lý đúng như 270 (PATINDEX có khoảng trắng, giữ nguyên phần đứng trước; chạy bằng sp_executesql).
 Ghi sổ MES.FVN_SchemaMigration CHỈ khi procedure đã có marker, nên batch lỗi rồi GO tiếp cũng không ghi sổ sai.
 Không đổi bảng / dữ liệu. Re-runnable (có marker). Cần 270. SQL Server 2016 RTM. THROW 63400-63406.
 Rollback: Rollback/275_ROLLBACK.sql. Chưa chạy trên SQL Server; viết từ đọc code.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63401,N'Migration 275 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270')
 THROW 63402,N'Cần áp dụng migration 270 trước migration 275.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL
 THROW 63403,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Issue.',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_CustomerOrderPartRequest_Issue';
DECLARE @Anchor nvarchar(max)=N'IF @RequestId<=0 OR @MaterialLotId<=0 OR @FromSlotId<=0 OR @Quantity<=0';
DECLARE @Marker nvarchar(100)=N'THROW 63400,';
DECLARE @Add nvarchar(max)=N'IF @Quantity<>FLOOR(@Quantity) THROW 63400,N''Số lượng xuất CORQ phải là số nguyên (chiếu slot FVN_SlotLot.Quantity là int, migration 270).'',1; ';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@New nvarchar(max),@n int,@AtA int,@AtC int,@Msg nvarchar(2048);

SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF @Def IS NULL THROW 63404,N'Migration 275: không đọc được định nghĩa procedure xuất.',1;

IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)>0
 PRINT N'Migration 275: procedure đã ở trạng thái đích, bỏ qua patch.';
ELSE
BEGIN
 /* Sổ ghi 275 nhưng procedure chưa có marker (lần chạy trước lỗi): bỏ dòng ghi sai. */
 DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275';

 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Anchor);
 IF @n<>1
 BEGIN SET @Msg=CONCAT(N'Migration 275: đoạn kiểm tra số lượng xuất hiện ',@n,N' lần (cần đúng 1); định nghĩa procedure đã đổi, cần xem tay.'); THROW 63405,@Msg,1; END;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,@Add+@Anchor);

 /* OBJECT_DEFINITION trả về văn bản CREATE hoặc ALTER cuối cùng; đổi tiêu đề thành ALTER (giống migration 270). */
 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@New);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@New);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @New=STUFF(@New,@AtC,6,N'ALTER');
 ELSE THROW 63405,N'Migration 275: không nhận ra đầu CREATE/ALTER của procedure xuất.',1;

 EXEC sys.sp_executesql @New;
 IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  THROW 63406,N'Migration 275: patch không có hiệu lực.',1;
END
GO
IF CHARINDEX(N'THROW 63400,' COLLATE Latin1_General_100_BIN2,
   OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P')) COLLATE Latin1_General_100_BIN2)>0
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('275',N'CORQ issue requires integer quantity (matches slot projection of 270)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275';
SELECT CASE WHEN CHARINDEX(N'THROW 63400,' COLLATE Latin1_General_100_BIN2,
         OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P')) COLLATE Latin1_General_100_BIN2)>0
       THEN N'PATCHED' ELSE N'NOT PATCHED' END AS IssueProcState;
GO
