/* 390 (trước đây đặt nhầm số 373; marker truyền cho helper là TOKEN không kèm /* */ để kiểm tra 'đã vá' đúng khi chạy lại): hoàn tất review reader FG HU nhiều LOT sau 372. Sau 389. Chạy lại được.
   1. HandlingUnitOperation_Post: bắt buộc có dòng cho TẤT CẢ LOT của mọi HU trong chứng từ. Trước đây HU nguồn nhiều LOT chỉ cần
      1 dòng LOT là bị RETIRED, các LOT còn lại biến mất khỏi sổ HU (vi phạm Q_LOT = tổng Q_HU hiệu lực).
   2. Post: lấy @@ROWCOUNT ngay sau UPDATE (trước đây EXEC sp_set_session_context nằm giữa UPDATE và kiểm tra).
   3. FgCombine_Pick: nhánh giữ chỗ chỉ nhận thùng đúng một dòng nội dung.
   Post VẪN ở REVIEW: 316 yêu cầu kiểm thử tích hợp trên DB (SPLIT/MERGE nhiều LOT, gọi lại cùng khóa, hai người ghi sổ). Không đổi cờ. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65300,N'Migration 390 chỉ chạy trên FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='389') THROW 65302,N'Cần migration 389 trước 390.',1;
GO
IF OBJECT_ID(N'dbo.usp_FVN_390_PatchProc',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_390_PatchProc AS RETURN;');
GO
ALTER PROCEDURE dbo.usp_FVN_390_PatchProc
 @Proc sysname,@Old nvarchar(max),@New nvarchar(max),@Marker nvarchar(80)
AS
BEGIN
 /* Vá procedure bằng khớp chuỗi KHÔNG phụ thuộc khoảng trắng/xuống dòng (CRLF/LF, tab, số dấu cách).
    Chỉ so sánh phần ký tự không phải khoảng trắng; vùng được thay vẫn là đoạn gốc đúng vị trí trong procedure. */
 SET NOCOUNT ON;
 DECLARE @Def nvarchar(max),@Pos int,@Occ int,@Len int,@DefC nvarchar(max),@OldC nvarchar(max),
         @Idx int,@StartO int,@EndO int;
 DECLARE @Map TABLE(K int NOT NULL PRIMARY KEY,P int NOT NULL);
 SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
 IF @Def IS NULL THROW 65310,N'Không đọc được procedure cần vá.',1;
 IF CHARINDEX(@Marker,@Def)>0 RETURN;

 SET @Len=LEN(@Def+N'x')-1;
 INSERT @Map(K,P)
 SELECT ROW_NUMBER() OVER(ORDER BY t.P),t.P
 FROM (SELECT TOP(@Len) ROW_NUMBER() OVER(ORDER BY (SELECT NULL)) AS P
       FROM sys.all_columns a CROSS JOIN sys.all_columns b) t
 WHERE SUBSTRING(@Def,t.P,1) COLLATE Latin1_General_BIN2 NOT IN (N' ',NCHAR(9),NCHAR(10),NCHAR(13),NCHAR(160));

 SET @DefC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Def COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 SET @OldC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Old COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 IF (SELECT COUNT(*) FROM @Map)<>LEN(@DefC) THROW 65313,N'373: bản đồ vị trí không khớp độ dài procedure (kiểm tra ký tự khoảng trắng lạ).',1;

 SET @Occ=(LEN(@DefC)-LEN(REPLACE(@DefC,@OldC,N'')))/NULLIF(LEN(@OldC),0);
 IF ISNULL(@Occ,0)<>1
 BEGIN
  DECLARE @Diag nvarchar(2048),@A int,@S int,@Snip nvarchar(400)=N'(không thấy điểm neo)';
  SET @A=CHARINDEX(LEFT(@OldC,30),@DefC);
  IF @A>0 BEGIN SELECT @S=P FROM @Map WHERE K=@A; SET @Snip=SUBSTRING(@Def,@S,400); END;
  SET @Diag=LEFT(CONCAT(N'373 PATCH MISMATCH | Proc=',@Proc,
                   N' | Marker=',@Marker,
                   N' | MatchCount=',ISNULL(@Occ,0),
                   N' | Expected=',LEFT(@Old,300),
                   N' | LiveNearAnchor=',@Snip),2048);
  THROW 65311,@Diag,1;
 END;

 SET @Idx=CHARINDEX(@OldC,@DefC);
 SELECT @StartO=P FROM @Map WHERE K=@Idx;
 SELECT @EndO=P FROM @Map WHERE K=@Idx+LEN(@OldC)-1;
 SET @Def=STUFF(@Def,@StartO,@EndO-@StartO+1,@New);

 SET @Pos=CHARINDEX(N'CREATE PROCEDURE',UPPER(@Def));
 IF @Pos>0 SET @Def=STUFF(@Def,@Pos,6,N'ALTER');
 ELSE
 BEGIN
  SET @Pos=CHARINDEX(N'CREATE PROC',UPPER(@Def));
  IF @Pos>0 SET @Def=STUFF(@Def,@Pos,6,N'ALTER');
  ELSE IF CHARINDEX(N'ALTER PROCEDURE',UPPER(@Def))=0 AND CHARINDEX(N'ALTER PROC',UPPER(@Def))=0
   THROW 65312,N'Không nhận diện được CREATE/ALTER procedure.',1;
 END;
 EXEC sys.sp_executesql @Def;
END;;;
GO
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Old nvarchar(max),@New nvarchar(max);
 SET @Old=N'THROW 59929,N''Tổng số lượng nguồn và đầu ra phải cân bằng theo từng LOT.'',1;';
 SET @New=N'THROW 59929,N''Tổng số lượng nguồn và đầu ra phải cân bằng theo từng LOT.'',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c
                  WHERE c.HandlingUnitId IN(SELECT HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId)
                    AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine l
                                   WHERE l.OperationId=@OperationId AND l.HandlingUnitId=c.HandlingUnitId AND l.MaterialLotId=c.MaterialLotId))
            THROW 65301,N''HU nhiều LOT: chứng từ phải có dòng cho TẤT CẢ LOT của mỗi HU (nguồn và đầu ra); thiếu dòng sẽ làm mất số lượng LOT.'',1; /* 373_POST_COVERAGE */';
 EXEC dbo.usp_FVN_390_PatchProc N'MES.usp_FVN_HandlingUnitOperation_Post',@Old,@New,N'373_POST_COVERAGE';
 SET @Old=N'UPDATE MES.FVN_HandlingUnitOperation SET OperationStatus=''POSTED'',PostedBy=@ActorCode,PostedAtUtc=SYSUTCDATETIME() WHERE OperationId=@OperationId AND OperationStatus=''DRAFT''; EXEC sys.sp_set_session_context @key=N''FVN_HU_OPERATION_POST'',@value=0; IF @@ROWCOUNT<>1 THROW 59930,N''Chứng từ đã được người khác ghi sổ hoặc thay đổi.'',1;';
 SET @New=N'DECLARE @Rc373 int;
        UPDATE MES.FVN_HandlingUnitOperation SET OperationStatus=''POSTED'',PostedBy=@ActorCode,PostedAtUtc=SYSUTCDATETIME()
        WHERE OperationId=@OperationId AND OperationStatus=''DRAFT'';
        SET @Rc373=@@ROWCOUNT; /* 373_POST_ROWCOUNT: lấy ngay sau UPDATE, trước EXEC làm đổi @@ROWCOUNT */
        EXEC sys.sp_set_session_context @key=N''FVN_HU_OPERATION_POST'',@value=0;
        IF @Rc373<>1 THROW 59930,N''Chứng từ đã được người khác ghi sổ hoặc thay đổi.'',1;';
 EXEC dbo.usp_FVN_390_PatchProc N'MES.usp_FVN_HandlingUnitOperation_Post',@Old,@New,N'373_POST_ROWCOUNT';
 SET @Old=N'(b.HandlingUnitStatus=''SEALED'' AND b.EffectiveQty>0';
 SET @New=N'(b.HandlingUnitStatus=''SEALED'' AND b.EffectiveQty>0 AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent n373 WHERE n373.HandlingUnitId=b.HandlingUnitId)=1 /* 373_PICK_SINGLE_LOT */';
 EXEC dbo.usp_FVN_390_PatchProc N'MES.usp_FVN_FgCombine_Pick',@Old,@New,N'373_PICK_SINGLE_LOT';

 DECLARE @Ev nvarchar(120)=N'373 (2026-12-19): đọc code; CHƯA kiểm thử tích hợp trên DB.';
 UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status='MULTILOT_READY',UpdatedBy=N'MIGRATION-373',
        Evidence=LEFT(CASE ReaderName
          WHEN N'MES.usp_FVN_Delivery_ScanAndAllocate' THEN N'312 vá chuyển HU nhiều LOT sang ScanMultiLotHandlingUnit (marker /* 312 */); nhánh một LOT giữ nguyên. '
          WHEN N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit' THEN N'312/317: khóa phiên và dòng, giữ chỗ đúng từng LOT, idempotent theo QrHash, cổng FIFO 317; HU nhiều LOT không vào phiếu ghép (IsFree=0). '
          WHEN N'MES.usp_FVN_FgCombine_Pick' THEN N'373: nhánh giữ chỗ chỉ nhận thùng đúng 1 dòng nội dung; nhánh IsFree đã loại thùng nhiều LOT từ 312. '
          WHEN N'MES.usp_FVN_FgCombine_Targets' THEN N'Chỉ đếm thùng IsFree=1 (1 LOT) gom theo LOT; thùng nhiều LOT không vào kế hoạch ghép. '
          WHEN N'MES.vw_FVN_HandlingUnitLegacyEvidence' THEN N'Gộp theo HU bằng SUM(PackedQty) và sự kiện cấp HU; không giả định 1 LOT. '
          WHEN N'PCTP.Modules.MesPlanning.UI.FormHandlingUnitPacking (C#)' THEN N'Lưới và in tem đọc vw_FVN_HandlingUnitLabel (1 dòng/HU từ 372) + ufn_FVN_HandlingUnitLabelMerge; chỉ hiển thị. '
          END+@Ev,400)
 WHERE ReaderName IN(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'MES.usp_FVN_FgCombine_Pick',N'MES.usp_FVN_FgCombine_Targets',N'MES.vw_FVN_HandlingUnitLegacyEvidence',N'PCTP.Modules.MesPlanning.UI.FormHandlingUnitPacking (C#)');
 IF @@ROWCOUNT<>6 THROW 65303,N'Không cập nhật đủ reader trong sổ.',1;
 UPDATE MES.FVN_HandlingUnitMultiLotReader SET UpdatedBy=N'MIGRATION-373',
        Evidence=N'373: đã thêm kiểm tra phủ đủ LOT và sửa @@ROWCOUNT; chờ kiểm thử tích hợp (SPLIT/MERGE nhiều LOT, gọi lại cùng khóa, hai người ghi sổ).'
 WHERE ReaderName=N'MES.usp_FVN_HandlingUnitOperation_Post' AND Status='REVIEW';

 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='390')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('390',N'Multi-LOT HU: Post coverage guard, Pick single-lot, reader registry');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
DROP PROCEDURE dbo.usp_FVN_390_PatchProc;
GO
SELECT ReaderScope,Status,COUNT(*) AS ReaderCount FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope='FG' GROUP BY ReaderScope,Status;
SELECT ReaderName,Status FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope='FG' AND Status IN('GUARDED','REVIEW') ORDER BY ReaderName;
GO
