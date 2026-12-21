/* 389 (trước đây đặt nhầm số 372): sửa 3 lỗi HU nhiều LOT tìm thấy khi review reader FG (ALLOW_FG đang bật). Sau 371. Chạy lại được.
   1. vw_FVN_FgCartonBalance: SPLIT_OUT/MERGE_OUT trừ theo HU nên thùng nhiều LOT bị trừ lặp ở mọi dòng LOT -> trừ theo (HU, LOT).
   2. vw_FVN_HandlingUnitLabel: join 1-n làm 1 tem ra N dòng -> 1 dòng/HU, SL cộng, chuỗi LOT khi >1 LOT.
   3. usp_FVN_Delivery_Confirm: so ScanQty (tổng HU) với PackedQty từng dòng LOT nên HU nhiều LOT luôn lỗi 60074 -> so với tổng HU.
   Chỉ đổi trạng thái reader đã đọc và có bằng chứng; reader chưa review giữ REVIEW. Không đổi cờ MULTILOT_HU_MODE. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65200,N'Migration 389 chỉ chạy trên FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='316') THROW 65201,N'Cần migration 316 trước 372.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL OR COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent',N'MaterialLotId') IS NULL
    THROW 65202,N'Thiếu MES.FVN_HandlingUnitMaterialEvent.MaterialLotId.',1;
GO
ALTER VIEW MES.vw_FVN_FgCartonBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.QrPayload,h.ContainerCode,h.HandlingUnitStatus,
       c.MaterialLotId,c.PartNo,c.InternalLotNo,c.ProductionLotCode,c.PackedQty,
       c.PackedQty-ISNULL(x.OutQty,0) AS EffectiveQty,
       pk.MinCloseQty,
       CASE WHEN pk.MinCloseQty>0 AND c.PackedQty-ISNULL(x.OutQty,0)<pk.MinCloseQty THEN 1 ELSE 0 END AS IsPartial,
       CASE WHEN h.HandlingUnitStatus='SEALED' AND h.ShippedAtUtc IS NULL AND ml.LotType='FG'
                 AND c.PackedQty-ISNULL(x.OutQty,0)>0
                 AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent n WHERE n.HandlingUnitId=h.HandlingUnitId)=1
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>'RELEASED')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y JOIN MES.FVN_FgLotCombine g ON g.FgLotCombineId=y.FgLotCombineId
                                WHERE y.HandlingUnitId=h.HandlingUnitId AND g.Status='OPEN')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.HandlingUnitId=h.HandlingUnitId AND ct.ReceivedQty<ct.PlannedQty)
            THEN 1 ELSE 0 END AS IsFree
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY (SELECT SUM(e.Quantity) AS OutQty FROM MES.FVN_HandlingUnitMaterialEvent e
             WHERE e.HandlingUnitId=h.HandlingUnitId AND e.MaterialLotId=c.MaterialLotId   /* 372: trừ theo TỪNG LOT của thùng */
               AND e.EventType IN('SPLIT_OUT','MERGE_OUT')) x
OUTER APPLY (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic
             WHERE ic.SiteCode=h.SiteCode AND ic.Code=c.PartNo) pk;
GO
ALTER VIEW MES.vw_FVN_HandlingUnitLabel
AS
SELECT h.HandlingUnitId,h.HandlingUnitUid,h.SiteCode,h.ContainerCode,h.QrPayload,
       h.HandlingUnitType,h.HandlingUnitStatus,
       a.PartNo,
       CASE WHEN a.LotCount>1 THEN ch.LotChain ELSE a.InternalLotNo END AS InternalLotNo,
       CASE WHEN a.LotCount>1 THEN ch.LotChain ELSE a.ProductionLotCode END AS ProductionLotCode,
       a.PackedQty,a.LotType,a.LotStatus,h.CreatedAtUtc,h.SealedAtUtc,
       a.LotCount
FROM MES.FVN_HandlingUnit h
OUTER APPLY (SELECT MAX(c.PartNo) AS PartNo,MAX(c.InternalLotNo) AS InternalLotNo,MAX(c.ProductionLotCode) AS ProductionLotCode,
                    SUM(c.PackedQty) AS PackedQty,MAX(ml.LotType) AS LotType,MAX(ml.LotStatus) AS LotStatus,
                    COUNT(c.HandlingUnitId) AS LotCount
             FROM MES.FVN_HandlingUnitContent c
             LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
             WHERE c.HandlingUnitId=h.HandlingUnitId) a
OUTER APPLY (SELECT LEFT(STUFF((SELECT N','+c2.InternalLotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,c2.PackedQty))
                                FROM MES.FVN_HandlingUnitContent c2 WHERE c2.HandlingUnitId=h.HandlingUnitId
                                ORDER BY c2.MaterialLotId
                                FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N''),600) AS LotChain) ch;
GO
IF OBJECT_ID(N'dbo.usp_FVN_389_PatchProc',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_389_PatchProc AS RETURN;');
GO
ALTER PROCEDURE dbo.usp_FVN_389_PatchProc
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
 IF @Def IS NULL
 BEGIN
  DECLARE @NoDef nvarchar(400)=CONCAT(N'Không đọc được procedure cần vá: ',@Proc,N' (không tồn tại, hoặc không phải procedure).');
  THROW 65210,@NoDef,1;
 END;
 IF CHARINDEX(@Marker,@Def)>0 RETURN;

 SET @Len=LEN(@Def+N'x')-1;
 INSERT @Map(K,P)
 SELECT ROW_NUMBER() OVER(ORDER BY t.P),t.P
 FROM (SELECT TOP(@Len) ROW_NUMBER() OVER(ORDER BY (SELECT NULL)) AS P
       FROM sys.all_columns a CROSS JOIN sys.all_columns b) t
 WHERE SUBSTRING(@Def,t.P,1) COLLATE Latin1_General_BIN2 NOT IN (N' ',NCHAR(9),NCHAR(10),NCHAR(13),NCHAR(160));

 SET @DefC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Def COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 SET @OldC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Old COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 IF (SELECT COUNT(*) FROM @Map)<>LEN(@DefC) THROW 65213,N'372: bản đồ vị trí không khớp độ dài procedure (kiểm tra ký tự khoảng trắng lạ).',1;

 SET @Occ=(LEN(@DefC)-LEN(REPLACE(@DefC,@OldC,N'')))/NULLIF(LEN(@OldC),0);
 IF ISNULL(@Occ,0)<>1
 BEGIN
  DECLARE @Diag nvarchar(2048),@A int,@S int,@Snip nvarchar(400)=N'(không thấy điểm neo)';
  SET @A=CHARINDEX(LEFT(@OldC,30),@DefC);
  IF @A>0 BEGIN SELECT @S=P FROM @Map WHERE K=@A; SET @Snip=SUBSTRING(@Def,@S,400); END;
  SET @Diag=LEFT(CONCAT(N'372 PATCH MISMATCH | Proc=',@Proc,
                   N' | Marker=',@Marker,
                   N' | MatchCount=',ISNULL(@Occ,0),
                   N' | Expected=',LEFT(@Old,300),
                   N' | LiveNearAnchor=',@Snip),2048);
  THROW 65211,@Diag,1;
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
   THROW 65212,N'Không nhận diện được CREATE/ALTER procedure.',1;
 END;
 EXEC sys.sp_executesql @Def;
END;;
GO
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Old nvarchar(max),@New nvarchar(max);
 SET @Old=N'JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId';
 SET @New=N'JOIN (SELECT HandlingUnitId,SUM(PackedQty) AS PackedQty FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId) c ON c.HandlingUnitId=s.HandlingUnitId /* 372_CONFIRM_HU_SUM */';
 EXEC dbo.usp_FVN_389_PatchProc N'MES.usp_FVN_Delivery_Confirm',@Old,@New,N'/* 372_CONFIRM_HU_SUM */';

 /* Sổ reader: chỉ reader đã đọc code + đã có sửa ở trên. Chưa có test tích hợp trên DB -> ghi rõ trong Evidence. */
 DECLARE @Ev nvarchar(400)=N'372 (2026-12-19): đọc code nhiều LOT, đã sửa lỗi nếu có; CHƯA kiểm thử tích hợp trên DB.';
 UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status='MULTILOT_READY',UpdatedBy=N'MIGRATION-372',
        Evidence=LEFT(CASE ReaderName
          WHEN N'MES.vw_FVN_FgCartonBalance' THEN N'372: trừ SPLIT_OUT/MERGE_OUT theo (HU,LOT); IsFree=0 khi HU >1 dòng nội dung. '
          WHEN N'MES.vw_FVN_HandlingUnitLabel' THEN N'372: 1 dòng/HU, cộng SL, chuỗi LOT. '
          WHEN N'MES.usp_FVN_Delivery_Confirm' THEN N'372: so tổng HU với ScanQty/AllocatedQty (trước đó luôn lỗi 60074 với HU nhiều LOT). '
          WHEN N'MES.usp_FVN_FgHU_Get' THEN N'311 gộp theo HU, phụ thuộc view cartonbalance đã sửa ở 372. '
          WHEN N'MES.usp_FVN_FgHU_LabelData' THEN N'311 gộp theo HU, phụ thuộc view cartonbalance đã sửa ở 372. '
          WHEN N'MES.usp_FVN_HandlingUnit_Transition' THEN N'Trạng thái theo HU; số lượng = SUM(PackedQty) mọi LOT. '
          WHEN N'MES.vw_FVN_HandlingUnitInventoryReconciliation' THEN N'Gom theo (Site,PartNo,LOT) từ từng dòng nội dung. '
          END+@Ev,400)
 WHERE ReaderName IN(N'MES.vw_FVN_FgCartonBalance',N'MES.vw_FVN_HandlingUnitLabel',N'MES.usp_FVN_Delivery_Confirm',
                     N'MES.usp_FVN_FgHU_Get',N'MES.usp_FVN_FgHU_LabelData',N'MES.usp_FVN_HandlingUnit_Transition',
                     N'MES.vw_FVN_HandlingUnitInventoryReconciliation');
 IF @@ROWCOUNT<>7 THROW 65203,N'Không cập nhật đủ 7 reader trong sổ.',1;
 /* Ghi chú (giữ REVIEW): lỗ hổng đã thấy nhưng chưa sửa */
 UPDATE MES.FVN_HandlingUnitMultiLotReader SET Evidence=N'372: chưa có kiểm tra HU đang giữ bởi FgLotCombine OPEN (đường 1 LOT có qua IsFree); chưa kiểm FIFO gate 317.'
 WHERE ReaderName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit' AND Status='REVIEW';
 UPDATE MES.FVN_HandlingUnitMultiLotReader SET Evidence=N'372: nhánh "thùng giữ bởi chứng từ OPEN của chính dòng" không kiểm số dòng nội dung; thùng nhiều LOT có thể bị lấy theo từng LOT.'
 WHERE ReaderName=N'MES.usp_FVN_FgCombine_Pick' AND Status='REVIEW';

 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='389')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('389',N'Multi-LOT HU fixes: FG carton balance, HU label, delivery confirm');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
DROP PROCEDURE dbo.usp_FVN_389_PatchProc;
GO
SELECT ReaderScope,Status,COUNT(*) AS ReaderCount FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope='FG' GROUP BY ReaderScope,Status;
SELECT ReaderName,Status FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope='FG' AND Status IN('GUARDED','REVIEW') ORDER BY ReaderName;
GO
