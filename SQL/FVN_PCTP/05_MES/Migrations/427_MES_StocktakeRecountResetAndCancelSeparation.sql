/* 427 - N-05: đổi số sau lượt đếm lại thì phải xác nhận lại. N-09: huỷ đợt SUBMITTED phải tách người như Reject.
   N-10: người từng nộp (kể cả trước khi mở lại) không được duyệt / từ chối / huỷ.
   Đây là thay đổi quy tắc nghiệp vụ: cần người phụ trách kho đồng ý. CHƯA chạy trên SQL Server. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66280,N'Migration 427 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='427' AND MigrationName<>N'Stocktake recount reset and cancel separation') THROW 66281,N'Số 427 đã dùng cho việc khác.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='425') THROW 66288,N'Cần 425 trước 427.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max),@h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_ApplyCounts'));
IF @d IS NULL THROW 66282,N'Thiếu MES.usp_FVN_Stocktake_ApplyCounts.',1;
IF CHARINDEX(N'WHEN PrevPass>=2 AND PrevQty=Qty THEN PrevPass',@d)=0
BEGIN
 IF CHARINDEX(N'WHEN PrevPass>=2 THEN PrevPass',@d)=0 THROW 66283,N'MES.usp_FVN_Stocktake_ApplyCounts khác bản dự kiến; không sửa gì.',1;
 SET @d=REPLACE(@d,N'WHEN PrevPass>=2 THEN PrevPass',N'WHEN PrevPass>=2 AND PrevQty=Qty THEN PrevPass');
 SET @h=PATINDEX(N'%CREATE%PROC%',@d);
 IF @h=0 THROW 66284,N'Không tìm thấy CREATE trong MES.usp_FVN_Stocktake_ApplyCounts.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Cancel'));
IF @d IS NULL THROW 66285,N'Thiếu MES.usp_FVN_Stocktake_Cancel.',1;
IF CHARINDEX(N'/*427*/',@d)=0
BEGIN
 IF CHARINDEX(N'UPDATE MES.FVN_StocktakeHeader SET Status=''CANCELLED''',@d)=0 THROW 66286,N'MES.usp_FVN_Stocktake_Cancel khác bản dự kiến; không sửa gì.',1;
 SET @d=REPLACE(@d,N'UPDATE MES.FVN_StocktakeHeader SET Status=''CANCELLED''',N'/*427*/IF @Status=''SUBMITTED'' AND (
     EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (MES.fn_FVN_Stocktake_IsSameActor(CreatedBy,@ActorCode)=1 OR MES.fn_FVN_Stocktake_IsSameActor(SubmittedBy,@ActorCode)=1))
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND MES.fn_FVN_Stocktake_IsSameActor(CountedBy,@ActorCode)=1)
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN(''COUNTED'',''LINE_ADDED'',''CONFIRMED_MATCH'',''IMPORTED'',''SUBMITTED'') AND MES.fn_FVN_Stocktake_IsSameActor(ActorCode,@ActorCode)=1))
   THROW 58463,N''Người huỷ đợt đã nộp phải khác người tạo, người đếm và người nộp.'',1;
  /*427end*/UPDATE MES.FVN_StocktakeHeader SET Status=''CANCELLED''');
 SET @h=PATINDEX(N'%CREATE%PROC%',@d);
 IF @h=0 THROW 66287,N'Không tìm thấy CREATE trong MES.usp_FVN_Stocktake_Cancel.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_ApproveAndPost'));
IF @d IS NULL THROW 66289,N'Thiếu MES.usp_FVN_Stocktake_ApproveAndPost.',1;
IF CHARINDEX(N'/*427*/',@d)=0
BEGIN
 IF CHARINDEX(N'IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)',@d)=0 THROW 66290,N'MES.usp_FVN_Stocktake_ApproveAndPost khác bản dự kiến; không sửa gì.',1;
 SET @d=REPLACE(@d,N'IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)',N'/*427*/IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType=''SUBMITTED'' AND MES.fn_FVN_Stocktake_IsSameActor(ActorCode,@ActorCode)=1)
   THROW 58456,N''Người duyệt phải khác người đã từng nộp đợt kiểm kê.'',1;
  /*427end*/IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)');
 SET @h=PATINDEX(N'%CREATE%PROC%',@d);
 IF @h=0 THROW 66291,N'Không tìm thấy CREATE trong MES.usp_FVN_Stocktake_ApproveAndPost.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Reject'));
IF @d IS NULL THROW 66292,N'Thiếu MES.usp_FVN_Stocktake_Reject.',1;
IF CHARINDEX(N'/*427*/',@d)=0
BEGIN
 IF CHARINDEX(N'UPDATE MES.FVN_StocktakeHeader SET Status=''REJECTED''',@d)=0 THROW 66293,N'MES.usp_FVN_Stocktake_Reject khác bản dự kiến; không sửa gì.',1;
 SET @d=REPLACE(@d,N'UPDATE MES.FVN_StocktakeHeader SET Status=''REJECTED''',N'/*427*/IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType=''SUBMITTED'' AND MES.fn_FVN_Stocktake_IsSameActor(ActorCode,@ActorCode)=1)
  BEGIN ROLLBACK TRANSACTION; THROW 58445,N''Người từ chối phải khác người đã từng nộp đợt kiểm kê.'',1; END;
 /*427end*/UPDATE MES.FVN_StocktakeHeader SET Status=''REJECTED''');
 SET @h=PATINDEX(N'%CREATE%PROC%',@d);
 IF @h=0 THROW 66294,N'Không tìm thấy CREATE trong MES.usp_FVN_Stocktake_Reject.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='427')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('427',N'Stocktake recount reset and cancel separation');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
