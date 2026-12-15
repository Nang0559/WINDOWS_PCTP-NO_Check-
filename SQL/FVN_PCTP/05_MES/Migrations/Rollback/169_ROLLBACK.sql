/*
 Rollback of migration 169 (restores the 163/165/168 definitions of the objects 169 replaced).
 - Procedures/trigger are restored to the exact text of 165 (SaveDraft, Retire), 168 (Publish) and 163 (trigger).
 - Objects introduced by 169 are dropped. MES.FVN_LotLayoutSiteReadiness is dropped only when it holds no rows;
   otherwise it is kept (it is audit data) and a message is printed.
 - Layouts created by usp_FVN_LotNoLayout_SeedSiteV1 are data and are NOT removed.
 - Removes the ledger row '169' so the migration can be applied again.
 Migration 168 has no automatic rollback: its label procedure replaces the migration 166 shape.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55775,N'Rollback 169 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='169')
 THROW 55776,N'Migration 169 is not recorded; nothing to roll back.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SaveDraft',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_SaveDraft;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_SaveDraft
 @SiteCode nvarchar(30),
 @LotType varchar(12),
 @LayoutId bigint=NULL,
 @LayoutMode varchar(12),
 @EffectiveFrom date,
 @MaxLotLength smallint,
 @SegmentsXml xml,
 @Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @LotType=UPPER(LTRIM(RTRIM(ISNULL(@LotType,''))));
 SET @LayoutMode=UPPER(LTRIM(RTRIM(ISNULL(@LayoutMode,''))));
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @SiteCode=N'' OR @LotType NOT IN('RAW','WIP','FG','PACK')
    OR @LayoutMode NOT IN('GENERATED','EXTERNAL') OR @EffectiveFrom IS NULL
    OR @MaxLotLength NOT BETWEEN 1 AND 120 OR @Actor IS NULL
    THROW 55674,N'Site, LotType, LayoutMode, EffectiveFrom, MaxLotLength and Actor are required.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
    THROW 55675,N'Site is not active.',1;
 IF @SegmentsXml IS NULL OR @SegmentsXml.exist('/Segments/Segment[1]')<>1
    THROW 55676,N'SegmentsXml must contain at least one Segment element.',1;

 /* XML input is intentional: SQL Server 2014 has no OPENJSON/ISJSON.
    The application sends a typed, escaped XML document; values are read as XML attributes. */
 DECLARE @Segments TABLE
 (
  SequenceNo int NOT NULL,SegmentCode varchar(30) NOT NULL,SegmentLength smallint NOT NULL,
  ValueSource varchar(40) NOT NULL,SourceParameter nvarchar(100) NULL,FormatCode varchar(20) NULL,IsRequired bit NOT NULL
 );
 INSERT @Segments(SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
 SELECT
  X.N.value('(@SequenceNo)[1]','int'),
  UPPER(LTRIM(RTRIM(X.N.value('(@SegmentCode)[1]','varchar(30)')))),
  X.N.value('(@SegmentLength)[1]','smallint'),
  UPPER(LTRIM(RTRIM(X.N.value('(@ValueSource)[1]','varchar(40)')))),
  NULLIF(X.N.value('string((@SourceParameter)[1])','nvarchar(100)'),N''),
  NULLIF(X.N.value('string((@FormatCode)[1])','varchar(20)'),''),
  CASE WHEN X.N.exist('@IsRequired')=1 THEN X.N.value('(@IsRequired)[1]','bit') ELSE 1 END
 FROM @SegmentsXml.nodes('/Segments/Segment') AS X(N);
 IF NOT EXISTS(SELECT 1 FROM @Segments)
    THROW 55677,N'At least one LOT segment is required.',1;
 IF EXISTS(SELECT 1 FROM @Segments WHERE SequenceNo<=0 OR SegmentCode='' OR SegmentLength NOT BETWEEN 0 AND 120 OR ValueSource='')
    THROW 55678,N'Segment sequence, code, length or source is invalid.',1;
 IF EXISTS(SELECT 1 FROM @Segments GROUP BY SequenceNo HAVING COUNT(*)>1)
    THROW 55679,N'Segment SequenceNo must be unique.',1;
 IF EXISTS(SELECT 1 FROM @Segments GROUP BY SegmentCode HAVING COUNT(*)>1)
    THROW 55680,N'SegmentCode must be unique within a layout.',1;
 IF EXISTS(SELECT 1 FROM @Segments WHERE ValueSource NOT IN
   ('PRODUCTION_DATE','ITEM_ID5','SHIFT_CODE_CHAR','SHIFT_CODE','GEAR_CODE',
    'PRODUCTION_LINE_CODE','MACHINE_CODE4','PRODUCTION_DEPARTMENT_CODE',
    'SITE_PLANT_CODE','LOT_PURPOSE_CODE','ORIGINAL_LOT'))
    THROW 55681,N'Unsupported ValueSource in LOT layout.',1;

 IF @LayoutMode='GENERATED'
 BEGIN
  IF (SELECT COUNT(*) FROM @Segments WHERE SequenceNo=(SELECT MIN(SequenceNo) FROM @Segments)
       AND SegmentCode='DATE' AND SegmentLength=6)<>1
      THROW 55682,N'Generated LOT must start with DATE of exactly six characters.',1;
  IF (SELECT COUNT(*) FROM @Segments WHERE SegmentCode='GEAR')<>1
      THROW 55683,N'Generated LOT must contain exactly one GEAR segment.',1;
  IF EXISTS(SELECT 1 FROM @Segments WHERE SegmentLength<=0)
      THROW 55684,N'Generated LOT segments must have positive fixed widths.',1;
  IF (SELECT SUM(CONVERT(int,SegmentLength)) FROM @Segments)>@MaxLotLength
      THROW 55685,N'Sum of segment widths exceeds MaxLotLength.',1;
  IF EXISTS(SELECT 1 FROM @Segments WHERE ValueSource='ORIGINAL_LOT')
      THROW 55686,N'ORIGINAL_LOT is allowed only in EXTERNAL layouts.',1;
 END
 ELSE
 BEGIN
  IF (SELECT COUNT(*) FROM @Segments)<>1
     OR NOT EXISTS(SELECT 1 FROM @Segments WHERE SegmentCode='EXTERNAL' AND ValueSource='ORIGINAL_LOT')
      THROW 55687,N'EXTERNAL layout must contain exactly one opaque EXTERNAL / ORIGINAL_LOT segment.',1;
 END;

 BEGIN TRY
  BEGIN TRANSACTION;
  IF @LayoutId IS NULL
  BEGIN
   DECLARE @VersionNo int;
   SELECT @VersionNo=ISNULL(MAX(VersionNo),0)+1
   FROM MES.FVN_LotNoLayout WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND LotType=@LotType;
   INSERT MES.FVN_LotNoLayout(SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,EffectiveFrom,MaxLotLength,CreatedBy)
   VALUES(@SiteCode,@LotType,@VersionNo,@LayoutMode,'DRAFT',@EffectiveFrom,@MaxLotLength,@Actor);
   SET @LayoutId=SCOPE_IDENTITY();
  END
  ELSE
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout WITH(UPDLOCK,HOLDLOCK)
                 WHERE LayoutId=@LayoutId AND SiteCode=@SiteCode AND LotType=@LotType AND LayoutStatus='DRAFT')
      THROW 55688,N'Only a DRAFT layout of the selected Site + LotType can be edited.',1;
   UPDATE MES.FVN_LotNoLayout
    SET LayoutMode=@LayoutMode,EffectiveFrom=@EffectiveFrom,MaxLotLength=@MaxLotLength
    WHERE LayoutId=@LayoutId;
   DELETE MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId;
  END;

  INSERT MES.FVN_LotNoLayoutSegment(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
  SELECT @LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired
  FROM @Segments ORDER BY SequenceNo;

  INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
  VALUES(@LayoutId,'SAVE',@Actor,N'Draft layout and ordered segments saved.');
  COMMIT TRANSACTION;
  SELECT @LayoutId LayoutId;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Retire',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_Retire;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_Retire
 @SiteCode nvarchar(30),@LayoutId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @Actor IS NULL THROW 55698,N'Actor is required.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @LotType varchar(12),@Status varchar(12),@EffectiveFrom date;
  SELECT @LotType=LotType,@Status=LayoutStatus,@EffectiveFrom=EffectiveFrom
  FROM MES.FVN_LotNoLayout WITH(UPDLOCK,HOLDLOCK)
  WHERE LayoutId=@LayoutId AND SiteCode=@SiteCode;
  IF @LotType IS NULL THROW 55699,N'Layout was not found for this Site.',1;
  IF @Status<>'PUBLISHED' THROW 55700,N'Only PUBLISHED layouts can be retired.',1;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout
                WHERE SiteCode=@SiteCode AND LotType=@LotType AND LayoutStatus='PUBLISHED'
                  AND LayoutId<>@LayoutId AND EffectiveFrom<=CONVERT(date,GETDATE()))
   THROW 55701,N'Cannot retire the only currently effective published layout for this Site + LotType.',1;
  UPDATE MES.FVN_LotNoLayout
   SET LayoutStatus='RETIRED',RetiredBy=@Actor,RetiredAtUtc=SYSUTCDATETIME()
   WHERE LayoutId=@LayoutId;
  INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
   VALUES(@LayoutId,'RETIRE',@Actor,N'Published layout retired. Existing LOTs retain their stored LayoutId.');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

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

IF OBJECT_ID(N'MES.tr_FVN_MaterialLot_AssignLotNoLayout',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_MaterialLot_AssignLotNoLayout;
GO
CREATE TRIGGER MES.tr_FVN_MaterialLot_AssignLotNoLayout ON MES.FVN_MaterialLot
AFTER INSERT
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Missing bigint;
 SELECT TOP(1) @Missing=i.MaterialLotId
 FROM inserted i
 OUTER APPLY MES.ufn_FVN_LotNoLayout_Resolve(i.SiteCode,i.LotType,ISNULL(i.ManufacturedDate,CONVERT(date,GETDATE()))) r
 WHERE r.LayoutId IS NULL;
 IF @Missing IS NOT NULL
  THROW 55637,N'No published internal LOT layout exists for this Site + LotType + date. LOT creation is blocked.',1;

 ;WITH Resolved AS
 (
  SELECT i.MaterialLotId,r.LayoutId,p.GearCode
  FROM inserted i
  CROSS APPLY MES.ufn_FVN_LotNoLayout_Resolve(i.SiteCode,i.LotType,ISNULL(i.ManufacturedDate,CONVERT(date,GETDATE()))) r
  OUTER APPLY MES.ufn_FVN_LotNo_Read(r.LayoutId,i.LotNo) p
 )
 UPDATE ml SET LotLayoutId=x.LayoutId,GearCode=x.GearCode
 FROM MES.FVN_MaterialLot ml JOIN Resolved x ON x.MaterialLotId=ml.MaterialLotId
 WHERE ml.LotLayoutId IS NULL;
END;
GO

IF OBJECT_ID(N'MES.ufn_FVN_LotNo_IsWellFormed',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNo_IsWellFormed;
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_ExportForDb57',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_ExportForDb57;
IF OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Checksum',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNoLayout_Checksum;
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SeedSiteV1',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_SeedSiteV1;
IF OBJECT_ID(N'MES.usp_FVN_LotLayoutReadiness_Set',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotLayoutReadiness_Set;
GO
IF OBJECT_ID(N'MES.FVN_LotLayoutSiteReadiness',N'U') IS NOT NULL
BEGIN
 IF EXISTS(SELECT 1 FROM MES.FVN_LotLayoutSiteReadiness)
  PRINT N'MES.FVN_LotLayoutSiteReadiness kept: it contains audit rows.';
 ELSE
  DROP TABLE MES.FVN_LotLayoutSiteReadiness;
END;
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='169';
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('168','169');
GO
