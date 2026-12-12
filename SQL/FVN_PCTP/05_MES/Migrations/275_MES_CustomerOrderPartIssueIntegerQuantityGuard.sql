/*
 Migration 275: xuất CORQ chỉ nhận số lượng NGUYÊN (khớp giới hạn chiếu slot của migration 270).

 Vấn đề: 270 chiếu slot khi NHẬN (PART -> FG) vào dbo.FVN_SlotLot.Quantity (int) và THROW 63012 nếu số lượng có phần lẻ.
 Nhưng bước XUẤT (MES.usp_FVN_CustomerOrderPartRequest_Issue) không chiếu slot (PART AVAILABLE -> PART BLOCKED cùng location)
 nên vẫn nhận số lẻ. Hàng đã xuất lẻ sẽ không nhận được vào FG (63012), chỉ còn đường trả về PART (269) rồi xuất lại.

 Sửa: patch MES.usp_FVN_CustomerOrderPartRequest_Issue bằng thay thế văn bản chính xác một lần trên OBJECT_DEFINITION
 (cùng cách 270/273, không ghi đè các patch trước): thêm kiểm tra @Quantity phải là số nguyên, THROW 63400.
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
DECLARE @Proc sysname=N'MES.usp_FVN_CustomerOrderPartRequest_Issue';
DECLARE @Anchor nvarchar(max)=N'IF @RequestId<=0 OR @MaterialLotId<=0 OR @FromSlotId<=0 OR @Quantity<=0';
DECLARE @Marker nvarchar(100)=N'THROW 63400,';
DECLARE @Add nvarchar(max)=N'IF @Quantity<>FLOOR(@Quantity) THROW 63400,N''Số lượng xuất CORQ phải là số nguyên (chiếu slot FVN_SlotLot.Quantity là int, migration 270).'',1; ';
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')),@New nvarchar(max),@n int,@p int;

IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)>0
 PRINT N'Migration 275: procedure đã ở trạng thái đích, bỏ qua patch.';
ELSE
BEGIN
 SET @n=(LEN(@Def)-LEN(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,N'')))/LEN(@Anchor);
 IF @n<>1 THROW 63404,N'Migration 275: đoạn kiểm tra số lượng của procedure xuất không còn đúng 1 lần; định nghĩa đã đổi, cần xem tay.',1;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,@Add+@Anchor);
 SET @p=CHARINDEX(N'PROCEDURE',@New);
 IF @p=0 THROW 63405,N'Migration 275: không tìm thấy từ khóa PROCEDURE.',1;
 SET @New=N'ALTER '+SUBSTRING(@New,@p,2147483647);
 EXEC(@New);
 IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  THROW 63406,N'Migration 275: patch không có hiệu lực.',1;
END
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('275',N'CORQ issue requires integer quantity (matches slot projection of 270)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275';
GO
