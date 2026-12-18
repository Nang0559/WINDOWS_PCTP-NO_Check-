/*
 Migration 371: route component HU split / split-multi / merge and component LOT issue
 through the shared HU QR allocator while preserving the legacy FVN1 issuer when
 canonical COMPONENT emission is disabled.
 Requires 350 and 369. SQL Server 2016. Forward-only, guarded exact-text patch.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65100,N'Migration 371 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='371') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='369')
 THROW 65101,N'Cần migrations 350 và 369 trước migration 371.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AllocateQr',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_MergedLot_Issue',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem',N'P') IS NULL
 THROW 65102,N'Thiếu allocator hoặc một procedure cần vá.',1;
GO

IF OBJECT_ID(N'dbo.usp_FVN_371_PatchProc',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE dbo.usp_FVN_371_PatchProc AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_371_PatchProc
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
 IF @Def IS NULL THROW 65110,N'Không đọc được procedure cần vá.',1;
 IF CHARINDEX(@Marker,@Def)>0 RETURN;

 SET @Len=LEN(@Def+N'x')-1;
 INSERT @Map(K,P)
 SELECT ROW_NUMBER() OVER(ORDER BY t.P),t.P
 FROM (SELECT TOP(@Len) ROW_NUMBER() OVER(ORDER BY (SELECT NULL)) AS P
       FROM sys.all_columns a CROSS JOIN sys.all_columns b) t
 WHERE SUBSTRING(@Def,t.P,1) COLLATE Latin1_General_BIN2 NOT IN (N' ',NCHAR(9),NCHAR(10),NCHAR(13),NCHAR(160));

 SET @DefC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Def COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 SET @OldC=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Old COLLATE Latin1_General_BIN2,N' ',N''),NCHAR(9),N''),NCHAR(10),N''),NCHAR(13),N''),NCHAR(160),N'');
 IF (SELECT COUNT(*) FROM @Map)<>LEN(@DefC) THROW 65113,N'371: bản đồ vị trí không khớp độ dài procedure (kiểm tra ký tự khoảng trắng lạ).',1;

 SET @Occ=(LEN(@DefC)-LEN(REPLACE(@DefC,@OldC,N'')))/NULLIF(LEN(@OldC),0);
 IF ISNULL(@Occ,0)<>1
 BEGIN
  DECLARE @Diag nvarchar(2048),@A int,@S int,@Snip nvarchar(400)=N'(không thấy điểm neo)';
  SET @A=CHARINDEX(LEFT(@OldC,30),@DefC);
  IF @A>0 BEGIN SELECT @S=P FROM @Map WHERE K=@A; SET @Snip=SUBSTRING(@Def,@S,400); END;
  SET @Diag=LEFT(CONCAT(N'371 PATCH MISMATCH | Proc=',@Proc,
                   N' | Marker=',@Marker,
                   N' | MatchCount=',ISNULL(@Occ,0),
                   N' | Expected=',LEFT(@Old,300),
                   N' | LiveNearAnchor=',@Snip),2048);
  THROW 65111,@Diag,1;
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
   THROW 65112,N'Không nhận diện được CREATE/ALTER procedure.',1;
 END;
 EXEC sys.sp_executesql @Def;
END;
GO

BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Old nvarchar(max),@New nvarchar(max);

 /* 1. Single component HU split: preserve source merged-lot lineage. */
 SET @Old=N'@ProductionLotCode nvarchar(120),@EffectiveQty decimal(19,6),@PartQty decimal(19,6),';
 SET @New=N'@ProductionLotCode nvarchar(120),@SourceMergedLotCode nvarchar(120),@AllocatedMergedLotCode nvarchar(120),@AllocatedQr nvarchar(120),@TargetMergedLotCode nvarchar(120),@QrLotCode nvarchar(120),@EffectiveQty decimal(19,6),@PartQty decimal(19,6),';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Split',@Old,@New,N'/* 371_SPLIT_VARS */';
 SET @Old=N'@PartNo=c.PartNo,@LotId=c.MaterialLotId,@ProductionLotCode=c.ProductionLotCode';
 SET @New=N'@PartNo=c.PartNo,@LotId=c.MaterialLotId,@ProductionLotCode=c.ProductionLotCode,@SourceMergedLotCode=h.MergedLotCode /* 371_SPLIT_SOURCE */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Split',@Old,@New,N'/* 371_SPLIT_SOURCE */';

 SET @Old=N'SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N''|'',REVERSE(h.QrPayload))-1))),0)+1
        FROM MES.FVN_HandlingUnit h
        WHERE LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
        SET @NextTemNo=ISNULL(@NextTemNo,1);
DECLARE @Shared362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Shared362 OUTPUT; IF @Shared362>@NextTemNo SET @NextTemNo=@Shared362;
        DECLARE @ExistingComponentTemNo int;
        SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0)
        FROM MES.FVN_ComponentLot
        WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
        IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
        SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo));
        WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
        BEGIN
            SET @NextTemNo+=1;
            SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo));
        END;
        IF LEN(@TargetQr)>120 THROW 61216, ''Generated tem QR exceeds 120 characters.'', 1;';
 SET @New=N'SET @TargetMergedLotCode=@SourceMergedLotCode; SET @QrLotCode=COALESCE(@SourceMergedLotCode,@LotNo);
         SET @AllocatedMergedLotCode=NULL; SET @AllocatedQr=NULL;
         EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''RAW'',
              @LotCode=@QrLotCode,@MergedLotCode=@AllocatedMergedLotCode OUTPUT,
              @QrPayload=@AllocatedQr OUTPUT,@TemNo=@NextTemNo OUTPUT;
         IF @AllocatedQr IS NOT NULL
         BEGIN SET @TargetQr=@AllocatedQr; SET @TargetMergedLotCode=COALESCE(@AllocatedMergedLotCode,@SourceMergedLotCode); END
         ELSE
         BEGIN
             SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N''|'',REVERSE(h.QrPayload))-1))),0)+1
             FROM MES.FVN_HandlingUnit h WHERE LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
             SET @NextTemNo=ISNULL(@NextTemNo,1); DECLARE @Shared362 int;
             EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Shared362 OUTPUT;
             IF @Shared362>@NextTemNo SET @NextTemNo=@Shared362;
             DECLARE @ExistingComponentTemNo int;
             SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0)
             FROM MES.FVN_ComponentLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
             IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
             SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo));
             WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
                OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
             BEGIN SET @NextTemNo+=1;
                   SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo)); END;
             IF LEN(@TargetQr)>120 THROW 61216, ''Generated tem QR exceeds 120 characters.'', 1;
         END; /* 371_SPLIT_ALLOCATOR */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Split',@Old,@New,N'/* 371_SPLIT_ALLOCATOR */';
 SET @Old=N'CreatedBy,SealedBy,SealedAtUtc)         VALUES(@SiteCode,@TargetCode,@TargetQr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());';
 SET @New=N'CreatedBy,SealedBy,SealedAtUtc,MergedLotCode)         VALUES(@SiteCode,@TargetCode,@TargetQr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME(),@TargetMergedLotCode); /* 371_SPLIT_HU */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Split',@Old,@New,N'/* 371_SPLIT_HU */';

 /* 2. Multi component split: allocate one canonical STT per child; legacy branch unchanged. */
 SET @Old=N'@Status varchar(16), @ShippedAt datetime2(3), @EffectiveQty decimal(19,6), @PartQty decimal(19,6),';
 SET @New=N'@Status varchar(16), @ShippedAt datetime2(3), @SourceMergedLotCode nvarchar(120), @AllocatedMergedLotCode nvarchar(120), @AllocatedQr nvarchar(120), @TargetMergedLotCode nvarchar(120), @QrLotCode nvarchar(120), @EffectiveQty decimal(19,6), @PartQty decimal(19,6),';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_SplitMulti',@Old,@New,N'/* 371_MULTI_VARS */';
 SET @Old=N'SELECT @HuId = h.HandlingUnitId, @Status = h.HandlingUnitStatus, @ShippedAt = h.ShippedAtUtc';
 SET @New=N'SELECT @HuId = h.HandlingUnitId, @Status = h.HandlingUnitStatus, @ShippedAt = h.ShippedAtUtc, @SourceMergedLotCode=h.MergedLotCode /* 371_MULTI_SOURCE */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_SplitMulti',@Old,@New,N'/* 371_MULTI_SOURCE */';
 SET @Old=N'SELECT @NextTemNo = ISNULL(MAX(TRY_CONVERT(int, RIGHT(h.QrPayload, CHARINDEX(N''|'', REVERSE(h.QrPayload)) - 1))), 0) + 1
             FROM MES.FVN_HandlingUnit h
             WHERE LEFT(h.QrPayload, LEN(@Prefix)) = @Prefix;
             SET @NextTemNo = ISNULL(@NextTemNo, 1); DECLARE @Shared362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Shared362 OUTPUT; IF @Shared362>@NextTemNo SET @NextTemNo=@Shared362;
             SELECT @ExistingTemNo = ISNULL(MAX(TRY_CONVERT(int, TemNo)), 0)
             FROM MES.FVN_ComponentLot WHERE SiteCode = @SiteCode AND PartNo = @PartNo AND MaterialLotId = @LotId;
             IF @ExistingTemNo >= @NextTemNo SET @NextTemNo = @ExistingTemNo + 1;
             SET @TargetQr = COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix + CONVERT(nvarchar(10), @NextTemNo));
             WHILE EXISTS (SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload = @TargetQr)
                OR EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload = @TargetQr)
             BEGIN
                 SET @NextTemNo += 1;
                 SET @TargetQr = COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix + CONVERT(nvarchar(10), @NextTemNo));
             END;
             IF LEN(@TargetQr) > 120 THROW 61461, ''QR tem con vượt 120 ký tự.'', 1;';
 SET @New=N'SET @TargetMergedLotCode=@SourceMergedLotCode; SET @QrLotCode=COALESCE(@SourceMergedLotCode,@LotNo); SET @AllocatedMergedLotCode=NULL; SET @AllocatedQr=NULL;
             EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''RAW'',
                  @LotCode=COALESCE(@SourceMergedLotCode,@LotNo),@MergedLotCode=@AllocatedMergedLotCode OUTPUT,
                  @QrPayload=@AllocatedQr OUTPUT,@TemNo=@NextTemNo OUTPUT;
             IF @AllocatedQr IS NOT NULL
             BEGIN SET @TargetQr=@AllocatedQr; SET @TargetMergedLotCode=COALESCE(@AllocatedMergedLotCode,@SourceMergedLotCode); END
             ELSE
             BEGIN
                 SELECT @NextTemNo = ISNULL(MAX(TRY_CONVERT(int, RIGHT(h.QrPayload, CHARINDEX(N''|'', REVERSE(h.QrPayload)) - 1))), 0) + 1
                 FROM MES.FVN_HandlingUnit h WHERE LEFT(h.QrPayload, LEN(@Prefix)) = @Prefix;
                 SET @NextTemNo=ISNULL(@NextTemNo,1); DECLARE @Shared362 int;
                 EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Shared362 OUTPUT;
                 IF @Shared362>@NextTemNo SET @NextTemNo=@Shared362;
                 SELECT @ExistingTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0) FROM MES.FVN_ComponentLot
                 WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
                 IF @ExistingTemNo>=@NextTemNo SET @NextTemNo=@ExistingTemNo+1;
                 SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo));
                 WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
                    OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
                 BEGIN SET @NextTemNo+=1;
                       SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo)); END;
                 IF LEN(@TargetQr)>120 THROW 61461, ''QR tem con vượt 120 ký tự.'', 1;
             END; /* 371_MULTI_ALLOCATOR */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_SplitMulti',@Old,@New,N'/* 371_MULTI_ALLOCATOR */';
 SET @Old=N'CreatedBy, SealedBy, SealedAtUtc)             VALUES(@SiteCode, @TargetCode, @TargetQr, ''BOX'', ''SEALED'', @ActorCode, @ActorCode, SYSUTCDATETIME());';
 SET @New=N'CreatedBy, SealedBy, SealedAtUtc, MergedLotCode)             VALUES(@SiteCode, @TargetCode, @TargetQr, ''BOX'', ''SEALED'', @ActorCode, @ActorCode, SYSUTCDATETIME(), @TargetMergedLotCode); /* 371_MULTI_HU */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_SplitMulti',@Old,@New,N'/* 371_MULTI_HU */';

 /* 3. HU merge: keep a common GH- lineage; create a new GH- only for canonical mixed-lineage merge. */
 SET @Old=N'ProductionLotCode nvarc' + N'har(120) NULL,
             Quantity decimal(19,6) NOT NULL';
 SET @New=N'ProductionLotCode nvarchar(120) NULL,
             MergedLotCode nvarchar(120) NULL,
             Quantity decimal(19,6) NOT NULL /* 371_MERGE_SOURCE_SCHEMA */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Merge',@Old,@New,N'/* 371_MERGE_SOURCE_SCHEMA */';
 SET @Old=N'INSERT #Source(HandlingUnitId,QrPayload,PartNo,MaterialLotId,InternalLotNo,ProductionLotCode,Quantity)
         SELECT h.HandlingUnitId,h.QrPayload,c.PartNo,c.MaterialLotId,c.InternalLotNo,c.ProductionLotCode,b.PartNotIssuedQty';
 SET @New=N'INSERT #Source(HandlingUnitId,QrPayload,PartNo,MaterialLotId,InternalLotNo,ProductionLotCode,MergedLotCode,Quantity)
         SELECT h.HandlingUnitId,h.QrPayload,c.PartNo,c.MaterialLotId,c.InternalLotNo,c.ProductionLotCode,h.MergedLotCode,b.PartNotIssuedQty /* 371_MERGE_SOURCE */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Merge',@Old,@New,N'/* 371_MERGE_SOURCE */';
 SET @Old=N'@TotalQty decimal(19,6),@Prefix nvarchar(140),@NextTemNo int,@TargetQr nvarchar(120),
                 @TargetCode nvarchar(80),@TargetHuId bigint,@OperationId bigint;';
 SET @New=N'@TotalQty decimal(19,6),@Prefix nvarchar(140),@NextTemNo int,@TargetQr nvarchar(120),
                 @TargetCode nvarchar(80),@TargetHuId bigint,@OperationId bigint,
                 @SourceMergedLotCode nvarchar(120),@NewMergedLotCode nvarchar(120),@QrLotCode nvarchar(120),
                 @AllocatedQr nvarchar(120),@AllocatorMergedLotCode nvarchar(120),@CanonicalOn bit=0;';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Merge',@Old,@New,N'/* 371_MERGE_VARS */';
 SET @Old=N'SET @Prefix=N''FVN1|''+@LotNo+N''|'';
         IF EXISTS(SELECT 1 FROM #Source s JOIN MES.FVN_ComponentLotCombineLine y ON y.HandlingUnitId=s.HandlingUnitId JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'') THROW 61533, N''Có thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi ghép thùng.'', 1; IF EXISTS(SELECT 1 FROM #Source WHERE ISNULL(ProductionLotCode,N'''')<>(SELECT TOP(1) ISNULL(ProductionLotCode,N'''') FROM #Source ORDER BY HandlingUnitId)) THROW 61534, N''Chỉ ghép các thùng cùng ProductionLotCode; ghép khác mã sẽ làm mất truy xuất mã sản xuất.'', 1; EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo; IF LEN(@Prefix)+10>120 THROW 61225, ''LOT is too long to create a FVN1 tem QR.'', 1;
         SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N''|'',REVERSE(h.QrPayload))-1))),0)+1
         FROM MES.FVN_HandlingUnit h
         JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
         WHERE c.MaterialLotId=@LotId AND LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
         SET @NextTemNo=ISNULL(@NextTemNo,1);
         DECLARE @ExistingComponentTemNo int;
         SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0)
         FROM MES.FVN_ComponentLot
         WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
         IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
         SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
         WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
            OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
         BEGIN
             SET @NextTemNo+=1;
             SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
         END;
         IF LEN(@TargetQr)>120 THROW 61226, ''Generated tem QR exceeds 120 characters.'', 1;';
 SET @New=N'SET @Prefix=N''FVN1|''+@LotNo+N''|'';
         IF EXISTS(SELECT 1 FROM #Source s JOIN MES.FVN_ComponentLotCombineLine y ON y.HandlingUnitId=s.HandlingUnitId JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'') THROW 61533, N''Có thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi ghép thùng.'', 1; IF EXISTS(SELECT 1 FROM #Source WHERE ISNULL(ProductionLotCode,N'''')<>(SELECT TOP(1) ISNULL(ProductionLotCode,N'''') FROM #Source ORDER BY HandlingUnitId)) THROW 61534, N''Chỉ ghép các thùng cùng ProductionLotCode; ghép khác mã sẽ làm mất truy xuất mã sản xuất.'', 1;
         EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo;
         SELECT @CanonicalOn=CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind=''COMPONENT'' AND IsLegacy=0 AND IsEmitted=1 AND Prefix LIKE N''%|'') THEN 1 ELSE 0 END;
         SELECT @SourceMergedLotCode=MIN(MergedLotCode) FROM #Source HAVING COUNT(DISTINCT ISNULL(MergedLotCode,N''''))=1;
         SET @NewMergedLotCode=@SourceMergedLotCode;
         IF @CanonicalOn=1 AND EXISTS(SELECT 1 FROM #Source WHERE MergedLotCode IS NOT NULL)
            AND (SELECT COUNT(DISTINCT ISNULL(MergedLotCode,N'''')) FROM #Source)>1
         BEGIN
            DECLARE @MergeActor nvarchar(128)=@ActorCode;
            EXEC MES.usp_FVN_MergedLot_Issue @SiteCode=@SiteCode,@CreatedBy=@MergeActor,@MergedLotCode=@NewMergedLotCode OUTPUT;
         END;
         SET @QrLotCode=COALESCE(@NewMergedLotCode,@LotNo);
         SET @Prefix=N''FVN1|''+@QrLotCode+N''|'';
         SET @AllocatedQr=NULL; SET @AllocatorMergedLotCode=NULL;
         EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''RAW'',
              @LotCode=@QrLotCode,@MergedLotCode=@AllocatorMergedLotCode OUTPUT,@QrPayload=@AllocatedQr OUTPUT,@TemNo=@NextTemNo OUTPUT;
         IF @AllocatedQr IS NOT NULL SET @TargetQr=@AllocatedQr;
         ELSE
         BEGIN
            IF LEN(@Prefix)+10>120 THROW 61225, ''LOT is too long to create a FVN1 tem QR.'', 1;
            SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N''|'',REVERSE(h.QrPayload))-1))),0)+1
            FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
            WHERE c.MaterialLotId=@LotId AND LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
            SET @NextTemNo=ISNULL(@NextTemNo,1);
            DECLARE @ExistingComponentTemNo int;
            SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0) FROM MES.FVN_ComponentLot
            WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
            IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
            SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
            WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
               OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
            BEGIN SET @NextTemNo+=1; SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo); END;
            IF LEN(@TargetQr)>120 THROW 61226, ''Generated tem QR exceeds 120 characters.'', 1;
         END; /* 371_MERGE_ALLOCATOR */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Merge',@Old,@New,N'/* 371_MERGE_ALLOCATOR */';
 SET @Old=N'CreatedBy,SealedBy,SealedAtUtc)         VALUES(@SiteCode,@TargetCode,@TargetQr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());';
 SET @New=N'CreatedBy,SealedBy,SealedAtUtc,MergedLotCode)         VALUES(@SiteCode,@TargetCode,@TargetQr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME(),@NewMergedLotCode); /* 371_MERGE_HU */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentHU_Merge',@Old,@New,N'/* 371_MERGE_HU */';

 /* 4. Component LOT issue: allocator supplies canonical QR and TemNo; old issuer remains fallback. */
 SET @Old=N'EXEC MES.usp_FVN_ComponentLot_NextTemNo @SiteCode = @SiteCode, @LotNo = @LotNo, @TemNo = @TemNo OUTPUT;
     DECLARE @Qr nvarchar(500) = COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'', @LotNo, @TemNo), N''FVN1|'' + @LotNo + N''|'' + CONVERT(nvarchar(10), @TemNo));';
 SET @New=N'DECLARE @Qr nvarchar(500),@AllocatedQr nvarchar(120),@AllocatedMergedLotCode nvarchar(120);
     EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''RAW'',@LotCode=@LotNo,
          @MergedLotCode=@AllocatedMergedLotCode OUTPUT,@QrPayload=@AllocatedQr OUTPUT,@TemNo=@TemNo OUTPUT;
     IF @AllocatedQr IS NOT NULL SET @Qr=@AllocatedQr;
     ELSE
     BEGIN
          EXEC MES.usp_FVN_ComponentLot_NextTemNo @SiteCode=@SiteCode,@LotNo=@LotNo,@TemNo=@TemNo OUTPUT;
          SET @Qr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@TemNo),N''FVN1|''+@LotNo+N''|''+CONVERT(nvarchar(10),@TemNo));
     END; /* 371_ISSUETEM_ALLOCATOR */';
 EXEC dbo.usp_FVN_371_PatchProc N'MES.usp_FVN_ComponentLot_IssueTem',@Old,@New,N'/* 371_ISSUETEM_ALLOCATOR */';

 /* Post-patch checks: all four target procedures contain allocator calls and markers. */
 IF CHARINDEX(N'/* 371_SPLIT_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split',N'P')))=0
 OR CHARINDEX(N'/* 371_MULTI_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti',N'P')))=0
 OR CHARINDEX(N'/* 371_MERGE_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge',N'P')))=0
 OR CHARINDEX(N'/* 371_ISSUETEM_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem',N'P')))=0
 THROW 65120,N'Post-patch marker check thất bại; rollback migration.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('371',N'Component HU split/merge and component LOT issue shared QR allocator');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
DROP PROCEDURE dbo.usp_FVN_371_PatchProc;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='371';
GO
