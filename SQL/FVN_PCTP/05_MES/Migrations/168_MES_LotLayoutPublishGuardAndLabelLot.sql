/*
 Migration 168: LOT layout publish guard and canonical LOT on production labels.
 Apply after 163, 164, 166, 167 and 165 (in that order).
 - B3: Publish validates every GENERATED layout against an allow-list table
       (SegmentCode <-> ValueSource <-> length <-> FormatCode <-> SourceParameter), so a layout that
       the generator cannot render (GEAR_CODE, LOT_PURPOSE_CODE, bad lengths, ZERO_PAD truncation)
       is rejected at Publish time instead of failing at production time.
 - Filtered unique index: at most one PUBLISHED layout per Site + LotType + EffectiveFrom.
 - 60-character ceiling for GENERATED layouts (EXTERNAL keeps 120).
 - B2: carton/pallet labels read the LOT stored on the order's ProductionLot (MaterialLot.LotNo);
       only when the order has no ProductionLot yet is the LOT built, using
       ProductionPartPolicy.OutputLotType (default FG) instead of a hard-coded FG.
 The ledger row is written in the last batch, after every postcondition has been verified, so a failed
 earlier batch cannot leave a ledger entry behind (tools that continue after errors, e.g. SSMS).
 SQL Server 2016 RTM compatible. No CREATE OR ALTER. THROW range 55740-55759.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55740,N'Migration 168 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='165')
 THROW 55741,N'Apply migration 165 (lifecycle procedures) before 168.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='166')
 THROW 55742,N'Apply migration 166 (dynamic LOT repair) before 168.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='167')
 THROW 55743,N'Apply migration 167 before 168.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='168')
 THROW 55744,N'Migration 168 is already recorded. Do not replay it.',1;
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionPartPolicy',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL
 THROW 55745,N'Required LOT layout / label objects are missing.',1;
/* A filtered index makes DML on MES.FVN_LotNoLayout require QUOTED_IDENTIFIER ON in the caller's
   stored procedure settings. Stop before touching anything if a lifecycle procedure was created with it OFF. */
IF EXISTS(SELECT 1 FROM sys.procedures p
          WHERE p.object_id IN(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SaveDraft'),OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Retire'),
                               OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish'))
            AND OBJECTPROPERTY(p.object_id,'ExecIsQuotedIdentOn')=0)
 THROW 55746,N'A LOT layout lifecycle procedure was created with QUOTED_IDENTIFIER OFF. Re-run migration 165 with SET QUOTED_IDENTIFIER ON, then apply 168.',1;
GO

/* 1. At most one PUBLISHED layout per Site + LotType + EffectiveFrom. */
IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout WHERE LayoutStatus='PUBLISHED'
          GROUP BY SiteCode,LotType,EffectiveFrom HAVING COUNT(*)>1)
 THROW 55747,N'Duplicate PUBLISHED layouts exist for the same Site + LotType + EffectiveFrom. Resolve them before applying 168.',1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_LotNoLayout') AND name=N'UX_FVN_LotNoLayout_Published_Effective')
 CREATE UNIQUE INDEX UX_FVN_LotNoLayout_Published_Effective
  ON MES.FVN_LotNoLayout(SiteCode,LotType,EffectiveFrom) WHERE LayoutStatus='PUBLISHED';
GO

/* 2. GENERATED layouts are capped at 60 characters; EXTERNAL layouts keep 120.
   Existing violating rows (if any) do not block the migration; the constraint is then added NOT trusted
   and still rejects new/changed rows. Publish rejects such layouts either way. */
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_LotNoLayout') AND name=N'CK_FVN_LotNoLayout_GeneratedMax60')
BEGIN
 IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout WHERE LayoutMode='GENERATED' AND MaxLotLength>60)
  ALTER TABLE MES.FVN_LotNoLayout WITH NOCHECK ADD CONSTRAINT CK_FVN_LotNoLayout_GeneratedMax60
   CHECK(LayoutMode<>'GENERATED' OR MaxLotLength<=60);
 ELSE
  ALTER TABLE MES.FVN_LotNoLayout WITH CHECK ADD CONSTRAINT CK_FVN_LotNoLayout_GeneratedMax60
   CHECK(LayoutMode<>'GENERATED' OR MaxLotLength<=60);
END;
GO

/* 3. Publishability check shared by Publish (and callable by the admin UI preview). */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_AssertPublishable',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_AssertPublishable;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_AssertPublishable
 @LayoutId bigint
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Mode varchar(12),@Max smallint,@Site nvarchar(30),@Bad nvarchar(400),@Total int;
 SELECT @Mode=LayoutMode,@Max=MaxLotLength,@Site=SiteCode FROM MES.FVN_LotNoLayout WHERE LayoutId=@LayoutId;
 IF @Mode IS NULL THROW 55750,N'Layout was not found.',1;
 IF @Mode<>'GENERATED' RETURN;

 SELECT @Total=SUM(CONVERT(int,SegmentLength)) FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId;
 IF @Max>60 OR ISNULL(@Total,0)>60
  THROW 55751,N'GENERATED layouts are limited to 60 characters (MaxLotLength and total segment width).',1;

 IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND IsRequired=0)
  THROW 55752,N'Every segment of a GENERATED layout must be required: the generator rejects an empty segment value.',1;

 /* Allow-list. NULL FormatCode / SourceParameter must match NULL. GEAR_CODE and LOT_PURPOSE_CODE are
    intentionally absent: no LOT writer supplies @GearCodeInput or @LotPurposeCode. */
 DECLARE @Rules TABLE
 (
  SegmentCode varchar(30) NOT NULL,ValueSource varchar(40) NOT NULL,SourceParameter nvarchar(100) NULL,
  FormatCode varchar(20) NULL,MinLen smallint NOT NULL,MaxLen smallint NOT NULL
 );
 INSERT @Rules(SegmentCode,ValueSource,SourceParameter,FormatCode,MinLen,MaxLen) VALUES
  ('DATE','PRODUCTION_DATE',NULL,NULL,6,6),
  ('DATE','PRODUCTION_DATE',NULL,'YYMMDD',6,6),
  ('DATE','PRODUCTION_DATE',NULL,'YYYYMMDD',8,8),
  ('ITEM','ITEM_ID5',NULL,NULL,5,5),
  ('ITEM','ITEM_ID5',NULL,'ZERO_PAD',5,30),
  ('SHIFT','SHIFT_CODE_CHAR',N'CHAR_INDEX=1',NULL,1,1),
  ('SHIFT','SHIFT_CODE',NULL,NULL,2,2),
  ('GEAR','SHIFT_CODE_CHAR',N'CHAR_INDEX=2',NULL,1,1),
  ('LINE','PRODUCTION_LINE_CODE',NULL,NULL,3,3),
  ('MACHINE','MACHINE_CODE4',NULL,NULL,4,4),
  ('DEPT','PRODUCTION_DEPARTMENT_CODE',NULL,NULL,4,4),
  ('PLANT','SITE_PLANT_CODE',NULL,NULL,2,2);

 SELECT TOP (1) @Bad=N'Segment '+s.SegmentCode+N' (ValueSource='+s.ValueSource
        +N', Length='+CONVERT(nvarchar(10),s.SegmentLength)
        +N', FormatCode='+ISNULL(s.FormatCode,N'NULL')
        +N', SourceParameter='+ISNULL(s.SourceParameter,N'NULL')
        +N') is not an allowed SegmentCode/ValueSource/length/FormatCode/SourceParameter combination.'
 FROM MES.FVN_LotNoLayoutSegment s
 WHERE s.LayoutId=@LayoutId
   AND NOT EXISTS(SELECT 1 FROM @Rules r
                  WHERE r.SegmentCode=s.SegmentCode AND r.ValueSource=s.ValueSource
                    AND ISNULL(r.SourceParameter,N'')=ISNULL(s.SourceParameter,N'')
                    AND ISNULL(r.FormatCode,'')=ISNULL(s.FormatCode,'')
                    AND s.SegmentLength BETWEEN r.MinLen AND r.MaxLen)
 ORDER BY s.SequenceNo;
 IF @Bad IS NOT NULL THROW 55753,@Bad,1;

 IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource='SITE_PLANT_CODE')
    AND NOT EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode WHERE SiteCode=@Site AND IsActive=1 AND LEN(PlantCode)=2)
  THROW 55754,N'Configure an active two-character PlantCode for this Site before publishing a layout with a PLANT segment.',1;
END;
GO

/* 4. Publish = migration 165 Publish + the allow-list check. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_Publish;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_Publish
 @SiteCode nvarchar(30),@LayoutId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @Actor IS NULL THROW 55690,N'Actor is required.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @LotType varchar(12),@Mode varchar(12),@EffectiveFrom date,@Max smallint,@Status varchar(12);
  SELECT @LotType=LotType,@Mode=LayoutMode,@EffectiveFrom=EffectiveFrom,@Max=MaxLotLength,@Status=LayoutStatus
  FROM MES.FVN_LotNoLayout WITH(UPDLOCK,HOLDLOCK)
  WHERE LayoutId=@LayoutId AND SiteCode=@SiteCode;
  IF @LotType IS NULL THROW 55691,N'Layout was not found for this Site.',1;
  IF @Status<>'DRAFT' THROW 55692,N'Only DRAFT layouts can be published.',1;
  IF @EffectiveFrom<=CONVERT(date,GETDATE())
      THROW 55693,N'New LOT layout versions must take effect on a future date. Backdating is prohibited.',1;
  IF @Mode='GENERATED'
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND SequenceNo=1 AND SegmentCode='DATE' AND SegmentLength=6)
    THROW 55694,N'Generated layout must start with DATE(6).',1;
   IF (SELECT COUNT(*) FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND SegmentCode='GEAR')<>1
    THROW 55695,N'Generated layout must contain exactly one GEAR segment.',1;
   IF (SELECT SUM(CONVERT(int,SegmentLength)) FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId)>@Max
    THROW 55696,N'Layout total length exceeds MaxLotLength.',1;
   EXEC MES.usp_FVN_LotNoLayout_AssertPublishable @LayoutId=@LayoutId;
  END;
  UPDATE MES.FVN_LotNoLayout
   SET LayoutStatus='PUBLISHED',PublishedBy=@Actor,PublishedAtUtc=SYSUTCDATETIME()
   WHERE LayoutId=@LayoutId;
  INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
   VALUES(@LayoutId,'PUBLISH',@Actor,N'Published with future EffectiveFrom='+CONVERT(nvarchar(10),@EffectiveFrom,120));
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

/* 5. Carton/pallet labels use the stored LOT of the order's ProductionLot, so the printed LOT always equals
   MaterialLot.LotNo (also after a layout is retired). Without a ProductionLot the LOT is built with the
   LotType from ProductionPartPolicy.OutputLotType (default FG when the part has no active policy).
   Token-based replacement (no fixed whitespace). Ledger is written only after all checks pass. */
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P'));
 DECLARE @Marker nvarchar(40)=N'/*LOT_LABEL_STORED_168*/';
 DECLARE @ExecStart int,@StmtEnd int,@GearTok int,@NamePos int,@KwAlter int,@KwCreate int,@KwRev int,@KwLen int,@KwStart int,@Pre nvarchar(max);
 IF @Def IS NULL THROW 55755,N'Cannot read MES.usp_FVN_ProductionOrder_LabelBuild.',1;

 IF CHARINDEX(@Marker,@Def)=0
 BEGIN
  IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@Def)=0 OR CHARINDEX(N'@GearCode=@GearCode OUTPUT',@Def)=0
   THROW 55756,N'Label builder is not at the migration 166 shape (nvarchar(120) LOT + layout outputs). Apply 166 first.',1;
  SET @ExecStart=CHARINDEX(N'EXEC MES.usp_FVN_BuildProductionLotNo',@Def);
  SET @GearTok=CHARINDEX(N'@GearCode=@GearCode OUTPUT',@Def,@ExecStart);
  SET @StmtEnd=CHARINDEX(N';',@Def,@GearTok);
  IF @ExecStart=0 OR @GearTok=0 OR @StmtEnd=0 THROW 55757,N'Could not locate the LOT builder call in the label procedure.',1;

  DECLARE @Stmt nvarchar(max)=SUBSTRING(@Def,@ExecStart,@StmtEnd-@ExecStart+1);
  DECLARE @NL nvarchar(4)=CHAR(13)+CHAR(10);
  DECLARE @Block nvarchar(max)=
   @Marker+@NL+
   N'        SELECT @LotType=ISNULL((SELECT TOP (1) OutputLotType FROM MES.FVN_ProductionPartPolicy'+@NL+
   N'                                WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1),''FG'');'+@NL+
   N'        DECLARE @StoredLotCount int=0;'+@NL+
   N'        SELECT @StoredLotCount=COUNT(DISTINCT ml.LotNo),@Lot=MIN(ml.LotNo),@LayoutId=MIN(ml.LotLayoutId),@GearCode=MIN(ml.GearCode)'+@NL+
   N'        FROM MES.FVN_ProductionLot pl JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId'+@NL+
   N'        WHERE pl.ProductionOrderId=@ProductionOrderId;'+@NL+
   N'        IF @StoredLotCount>1 THROW 55758,N''The production order has more than one stored LOT; the label LOT is ambiguous.'',1;'+@NL+
   N'        IF @StoredLotCount=0'+@NL+
   N'        '+@Stmt;
  SET @Def=STUFF(@Def,@ExecStart,@StmtEnd-@ExecStart+1,@Block);

  /* Normalize the header to ALTER PROCEDURE whatever the stored form is (CREATE PROC, CREATE  PROCEDURE, ALTER ...). */
  SET @NamePos=CHARINDEX(N'MES.usp_FVN_ProductionOrder_LabelBuild',@Def);
  SET @Pre=REVERSE(LEFT(@Def,@NamePos-1));
  SET @KwAlter=CHARINDEX(N'RETLA' COLLATE Latin1_General_CI_AS,@Pre);
  SET @KwCreate=CHARINDEX(N'ETAERC' COLLATE Latin1_General_CI_AS,@Pre);
  IF @KwAlter=0 AND @KwCreate=0 THROW 55759,N'Unexpected label procedure header.',1;
  SET @KwRev=CASE WHEN @KwAlter=0 THEN @KwCreate WHEN @KwCreate=0 THEN @KwAlter
                  WHEN @KwAlter<@KwCreate THEN @KwAlter ELSE @KwCreate END;
  SET @KwLen=CASE WHEN @KwRev=@KwAlter THEN 5 ELSE 6 END;
  SET @KwStart=@NamePos-@KwRev-@KwLen+1;
  SET @Def=STUFF(@Def,@KwStart,@NamePos-@KwStart,N'ALTER PROCEDURE ');

  EXEC sys.sp_executesql @Def;
 END;

 /* Post-conditions: every object this migration owns must be in its final shape before the ledger row. */
 IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_AssertPublishable',N'P') IS NULL
  OR CHARINDEX(N'usp_FVN_LotNoLayout_AssertPublishable',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish',N'P')))=0
  OR NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_LotNoLayout') AND name=N'UX_FVN_LotNoLayout_Published_Effective')
  OR NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_LotNoLayout') AND name=N'CK_FVN_LotNoLayout_GeneratedMax60')
  OR CHARINDEX(@Marker,OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P')))=0
  OR CHARINDEX(N'FVN_ProductionPartPolicy',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P')))=0
  THROW 55749,N'Post-check failed: migration 168 objects are not in their final shape. The ledger row was not written.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('168',N'LOT layout publish guard, unique PUBLISHED index, 60-char cap and stored-LOT carton/pallet labels');
 COMMIT TRANSACTION;
 SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='168';
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
