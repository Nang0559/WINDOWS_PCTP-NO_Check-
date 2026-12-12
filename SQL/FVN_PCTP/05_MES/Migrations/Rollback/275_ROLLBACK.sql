/* Rollback 275: bỏ kiểm tra số nguyên khỏi MES.usp_FVN_CustomerOrderPartRequest_Issue và xóa dòng ledger 275.
   Không mất dữ liệu (chỉ là procedure). Sau rollback, xuất số lẻ lại được nhưng nhận vào FG sẽ THROW 63012 (migration 270). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63410,N'Rollback 275 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL THROW 63411,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Issue.',1;
GO
DECLARE @Proc sysname=N'MES.usp_FVN_CustomerOrderPartRequest_Issue';
DECLARE @Add nvarchar(max)=N'IF @Quantity<>FLOOR(@Quantity) THROW 63400,N''Số lượng xuất CORQ phải là số nguyên (chiếu slot FVN_SlotLot.Quantity là int, migration 270).'',1; ';
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')),@New nvarchar(max),@n int,@p int;
IF CHARINDEX(@Add COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
 PRINT N'Rollback 275: procedure không có đoạn của 275, bỏ qua.';
ELSE
BEGIN
 SET @n=(LEN(@Def)-LEN(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'')))/LEN(@Add);
 IF @n<>1 THROW 63412,N'Rollback 275: đoạn của 275 không xuất hiện đúng 1 lần; xem tay.',1;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'');
 SET @p=CHARINDEX(N'PROCEDURE',@New);
 IF @p=0 THROW 63413,N'Rollback 275: không tìm thấy từ khóa PROCEDURE.',1;
 EXEC(N'ALTER '+SUBSTRING(@New,@p,2147483647));
END
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275';
GO
