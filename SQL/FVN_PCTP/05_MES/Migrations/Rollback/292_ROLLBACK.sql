/* Rollback 292: bỏ việc tự hủy chứng từ ghép OPEN khỏi MES.usp_FVN_Delivery_CancelSession và xóa dòng ledger 292.
   Không mất dữ liệu. Chứng từ đã bị hủy bởi 292 KHÔNG được khôi phục (VOID là trạng thái cuối). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61990,N'Rollback 292 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P') IS NULL THROW 61992,N'Thiếu MES.usp_FVN_Delivery_CancelSession.',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_Delivery_CancelSession';
DECLARE @Add nvarchar(max)=N' IF OBJECT_ID(N''MES.usp_FVN_FgLotCombine_ReleaseSession'',N''P'') IS NOT NULL BEGIN DECLARE @FgReason nvarchar(400)=LEFT(@Note,400); DECLARE @FgReleased TABLE(ReleasedCount int NOT NULL); INSERT @FgReleased EXEC MES.usp_FVN_FgLotCombine_ReleaseSession @DeliverySessionId=@DeliverySessionId,@Reason=@FgReason,@ActorCode=@CancelledBy; END;';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@New nvarchar(max),@n int,@AtA int,@AtC int;
SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF CHARINDEX(@Add COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
 PRINT N'Rollback 292: CancelSession không có đoạn của 292, bỏ qua.';
ELSE
BEGIN
 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Add);
 IF @n<>1 THROW 61995,N'Rollback 292: đoạn của 292 không xuất hiện đúng 1 lần; xem tay.',1;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Add COLLATE Latin1_General_100_BIN2,N'');
 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@New);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@New);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @New=STUFF(@New,@AtC,6,N'ALTER');
 ELSE THROW 61996,N'Rollback 292: không nhận ra đầu CREATE/ALTER.',1;
 EXEC sys.sp_executesql @New;
END
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292';
GO
