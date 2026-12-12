/* Rollback 276: trả MES.usp_FVN_CustomerOrderPartRequest_Import về kiểm tra Slgiao>0 (không kiểm số nguyên) và xóa dòng ledger 276.
   Không mất dữ liệu (chỉ là procedure). Sau rollback, dòng đơn có Slgiao lẻ lại tạo được request lẻ (không xuất đủ được nếu 275 còn). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63510,N'Rollback 276 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P') IS NULL THROW 63511,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Import.',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_CustomerOrderPartRequest_Import';
DECLARE @Old1 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN ''INVALID_ROW''';
DECLARE @New1 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR Qty<>FLOOR(Qty) OR OrderNo IS NULL THEN ''INVALID_ROW''';
DECLARE @Old2 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR OrderNo IS NULL THEN N''Thiếu số đơn hoặc Slgiao không hợp lệ.''';
DECLARE @New2 nvarchar(max)=N'WHEN Qty IS NULL OR Qty<=0 OR Qty<>FLOOR(Qty) OR OrderNo IS NULL THEN N''Thiếu số đơn hoặc Slgiao không hợp lệ (phải là số nguyên dương).''';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@n int,@AtA int,@AtC int;
SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF CHARINDEX(@New1 COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
 PRINT N'Rollback 276: procedure không có đoạn của 276, bỏ qua.';
ELSE
BEGIN
 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@New1 COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@New1);
 IF @n<>1 THROW 63512,N'Rollback 276: đoạn ResultCode của 276 không xuất hiện đúng 1 lần; xem tay.',1;
 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@New2 COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@New2);
 IF @n<>1 THROW 63513,N'Rollback 276: đoạn Message của 276 không xuất hiện đúng 1 lần; xem tay.',1;
 SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@New1 COLLATE Latin1_General_100_BIN2,@Old1);
 SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@New2 COLLATE Latin1_General_100_BIN2,@Old2);
 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@Def);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@Def);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @Def=STUFF(@Def,@AtC,6,N'ALTER');
 ELSE THROW 63514,N'Rollback 276: không nhận ra đầu CREATE/ALTER của procedure import.',1;
 EXEC sys.sp_executesql @Def;
END
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='276';
GO
