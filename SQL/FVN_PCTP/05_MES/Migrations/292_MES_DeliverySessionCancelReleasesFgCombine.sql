/*
 Migration 292: hủy phiên giao hàng (và tự nhả phiên nhàn rỗi) cũng HỦY chứng từ ghép LOT thành phẩm OPEN của phiên.

 Vấn đề: 291 có MES.usp_FVN_FgLotCombine_ReleaseSession nhưng chưa nối vào luồng hủy phiên. Thùng nằm trong chứng từ ghép OPEN bị giữ
 (không tách, không quét giao riêng lẻ), nên phiên bị hủy / hết hạn vẫn khóa thùng cho tới khi ai đó hủy chứng từ bằng tay.

 Sửa: patch MES.usp_FVN_Delivery_CancelSession (161) bằng thay thế văn bản chính xác đúng một lần trên OBJECT_DEFINITION (cách 270/275, giữ mọi patch trước):
   ngay sau bước chuyển phiên sang CANCELLED, trong CÙNG giao dịch, gọi MES.usp_FVN_FgLotCombine_ReleaseSession.
   Kết quả của thủ tục nhả (SELECT ReleasedCount) được nuốt bằng INSERT..EXEC để KHÔNG chen vào result set của CancelSession (C# đọc Tables[0]).
 MES.usp_FVN_Delivery_ReleaseStaleSessions gọi CancelSession nên được phủ theo. Thùng đã tách thật giữ nguyên SL mới (đúng như 291).
 Chỉ đổi thủ tục; không đổi bảng / dữ liệu. Re-runnable (có marker). Cần 291. THROW 61990-61996. SQL Server 2016 compatible.
 Rollback: Rollback/292_ROLLBACK.sql. Chưa chạy trên SQL Server; viết từ đọc code.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61990,N'Migration 292 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291') THROW 61991,N'Phải chạy migration 291 trước 292.',1;
IF OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P') IS NULL THROW 61992,N'Thiếu MES.usp_FVN_Delivery_CancelSession (161).',1;
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_ReleaseSession',N'P') IS NULL THROW 61993,N'Thiếu MES.usp_FVN_FgLotCombine_ReleaseSession (291).',1;
GO
DECLARE @Proc nvarchar(200)=N'MES.usp_FVN_Delivery_CancelSession';
DECLARE @Anchor nvarchar(max)=N'THROW 58454,N''Delivery session state changed before cancellation.'',1;';
DECLARE @Marker nvarchar(100)=N'usp_FVN_FgLotCombine_ReleaseSession';
DECLARE @Add nvarchar(max)=N' IF OBJECT_ID(N''MES.usp_FVN_FgLotCombine_ReleaseSession'',N''P'') IS NOT NULL BEGIN DECLARE @FgReason nvarchar(400)=LEFT(@Note,400); DECLARE @FgReleased TABLE(ReleasedCount int NOT NULL); INSERT @FgReleased EXEC MES.usp_FVN_FgLotCombine_ReleaseSession @DeliverySessionId=@DeliverySessionId,@Reason=@FgReason,@ActorCode=@CancelledBy; END;';
DECLARE @Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
DECLARE @Def nvarchar(max),@New nvarchar(max),@n int,@AtA int,@AtC int,@Msg nvarchar(2048);

SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
IF @Def IS NULL THROW 61994,N'Migration 292: không đọc được định nghĩa CancelSession.',1;

IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)>0
 PRINT N'Migration 292: CancelSession đã ở trạng thái đích, bỏ qua patch.';
ELSE
BEGIN
 DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292';   /* sổ ghi nhầm từ lần chạy lỗi trước */

 SET @n=(DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Anchor);
 IF @n<>1
 BEGIN SET @Msg=CONCAT(N'Migration 292: điểm neo trong CancelSession xuất hiện ',@n,N' lần (cần đúng 1); định nghĩa đã đổi, cần xem tay.'); THROW 61995,@Msg,1; END;
 SET @New=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Anchor COLLATE Latin1_General_100_BIN2,@Anchor+@Add);

 SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@New);
 SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@New);
 IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
 ELSE IF @AtC>0 SET @New=STUFF(@New,@AtC,6,N'ALTER');
 ELSE THROW 61996,N'Migration 292: không nhận ra đầu CREATE/ALTER của CancelSession.',1;

 EXEC sys.sp_executesql @New;
 IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  THROW 61996,N'Migration 292: patch không có hiệu lực.',1;
END
GO
IF CHARINDEX(N'usp_FVN_FgLotCombine_ReleaseSession' COLLATE Latin1_General_100_BIN2,
   OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P')) COLLATE Latin1_General_100_BIN2)>0
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('292',N'Delivery session cancel/auto-release also voids OPEN FG lot-combine documents (291 ReleaseSession wired in)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292';
SELECT CASE WHEN CHARINDEX(N'usp_FVN_FgLotCombine_ReleaseSession' COLLATE Latin1_General_100_BIN2,
         OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P')) COLLATE Latin1_General_100_BIN2)>0
       THEN N'PATCHED' ELSE N'NOT PATCHED' END AS CancelSessionState;
/* Chứng từ ghép còn OPEN của phiên đã CANCELLED (phải rỗng sau patch; nếu có là dữ liệu cũ cần hủy tay). */
SELECT c.FgLotCombineId,c.CombineNo,c.SiteCode,c.PartNo,c.DeliverySessionId,c.Status
FROM MES.FVN_FgLotCombine c
JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=c.DeliverySessionId
WHERE c.Status='OPEN' AND s.SessionStatus='CANCELLED';
GO
