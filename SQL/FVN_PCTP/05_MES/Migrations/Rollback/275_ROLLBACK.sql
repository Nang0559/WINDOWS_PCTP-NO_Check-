/* Rollback 275: bỏ kiểm tra số nguyên khỏi MES.usp_FVN_CustomerOrderPartRequest_Issue và xóa dòng ledger 275.
   Không mất dữ liệu (chỉ là procedure). Sau rollback, xuất số lẻ lại được nhưng nhận vào FG sẽ THROW 63012 (migration 270). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63410,N'Rollback 275 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL THROW 63411,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Issue.',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_CustomerOrderPartRequest_Issue';
DECLARE @Add nvarchar(max)=N'IF @Quantity<>FLOOR(@Quantity) THROW 63400,N''Số lượng xuất CORQ phải là số nguyên (chiếu slot FVN_SlotLot.Quantity là int, migration 270).'',1; ';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@New nvarchar(max),@n int,@AtA int,@AtC int;
SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF CHARINDEX(@Add COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
 PRINT N'Rollback 275: procedure không có đoạn của 275, bỏ qua.';
ELSE
BEGIN
 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Add);
 IF @n<>1 THROW 63412,N'Rollback 275: đoạn của 275 không xuất hiện đúng 1 lần; xem tay.',1;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'');
 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@New);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@New);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @New=STUFF(@New,@AtC,6,N'ALTER');
 ELSE THROW 63413,N'Rollback 275: không nhận ra đầu CREATE/ALTER của procedure xuất.',1;
 EXEC sys.sp_executesql @New;
END
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='275';
GO
