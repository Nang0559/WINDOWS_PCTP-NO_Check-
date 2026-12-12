/*
 Migration 169: remaining LOT layout hardening from the dynamic LOT review.
 Apply after 163, 164, 166, 167, 165 and 168.
 - Retire never removes the layout that is currently effective (the resolver would otherwise fall back to an
   older version, against the "no fallback" rule). New THROW 55760.
 - SaveDraft rejects MaxLotLength > 60 for GENERATED layouts (THROW 55761); Publish/CHECK already did.
 - Layout version >= 2 cannot be published until the Site has an append-only readiness record saying that
   DB57 local configuration is synchronised and legacy fixed-offset consumers are migrated (THROW 55762).
   MES.usp_FVN_LotLayoutReadiness_Set writes it. This is the DB57 / V2 gate.
 - MES.usp_FVN_LotNoLayout_SeedSiteV1 gives a Site created after migration 163 its V1 baseline
   (Publish forbids today/past EffectiveFrom, so such a Site could not create any LOT).
 - MaterialLot layout assignment: when ManufacturedDate is NULL, WIP/FG use the LOT's own DATE (YYMMDD, first
   segment by invariant) instead of today, so a late-entered old LOT is not bound to a newer layout.
 - MES.ufn_FVN_LotNo_IsWellFormed(LayoutId,LotNo): exact-length check the silent inline reader lacks.
 - MES.ufn_FVN_LotNoLayout_Checksum + MES.usp_FVN_LotNoLayout_ExportForDb57: DB57 receives a copy of the layout
   with a checksum; DB57 never queries MES (see 05_MES/Db57/DB57_LotNoLayoutLocalConfig.sql).
 Ledger row is written last, after post-checks. SQL Server 2016 RTM compatible. No CREATE-OR-ALTER syntax.
 THROW range 55760-55779. Rollback: Migrations/Rollback/169_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55764,N'Migration 169 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='165')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='168')
 THROW 55765,N'Apply migrations 165 and 168 before 169.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='169')
 THROW 55766,N'Migration 169 is already recorded. Do not replay it.',1;
IF OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Resolve',N'IF') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_LotNoLayout_AssertPublishable',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_SitePlantCode',N'U') IS NULL
 THROW 55767,N'Required LOT layout objects are missing.',1;
GO

/* 1. Append-only readiness record per Site. The newest row is the current state. */
IF OBJECT_ID(N'MES.FVN_LotLayoutSiteReadiness',N'U') IS NULL
 CREATE TABLE MES.FVN_LotLayoutSiteReadiness
 (
  ReadinessId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotLayoutSiteReadiness PRIMARY KEY,
  SiteCode nvarchar(30) NOT NULL,
  Db57LocalConfigReady bit NOT NULL,
  LegacyConsumersMigrated bit NOT NULL,
  ConfirmedBy nvarchar(100) NOT NULL,
  ConfirmedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LotLayoutSiteReadiness_At DEFAULT(SYSUTCDATETIME()),
  Note nvarchar(500) NULL,
  CONSTRAINT FK_FVN_LotLayoutSiteReadiness_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
 );
GO
IF OBJECT_ID(N'MES.usp_FVN_LotLayoutReadiness_Set',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotLayoutReadiness_Set;
GO
CREATE PROCEDURE MES.usp_FVN_LotLayoutReadiness_Set
 @SiteCode nvarchar(30),@Db57LocalConfigReady bit,@LegacyConsumersMigrated bit,@Actor nvarchar(100),@Note nvarchar(500)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @SiteCode=N'' OR @Db57LocalConfigReady IS NULL OR @LegacyConsumersMigrated IS NULL OR @Actor IS NULL
  THROW 55768,N'SiteCode, both readiness flags and Actor are required.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
  THROW 55769,N'Site is not active.',1;
 INSERT MES.FVN_LotLayoutSiteReadiness(SiteCode,Db57LocalConfigReady,LegacyConsumersMigrated,ConfirmedBy,Note)
 VALUES(@SiteCode,@Db57LocalConfigReady,@LegacyConsumersMigrated,@Actor,@Note);
 SELECT TOP (1) ReadinessId,SiteCode,Db57LocalConfigReady,LegacyConsumersMigrated,ConfirmedBy,ConfirmedAtUtc,Note
 FROM MES.FVN_LotLayoutSiteReadiness WHERE SiteCode=@SiteCode ORDER BY ReadinessId DESC;
END;
GO

/* 2. V1 baseline for a Site that has no layout for a LotType (created after migration 163). Same V1 as 163. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SeedSiteV1',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_SeedSiteV1;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_SeedSiteV1
 @SiteCode nvarchar(30),@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @SiteCode=N'' OR @Actor IS NULL THROW 55770,N'SiteCode and Actor are required.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
  THROW 55771,N'Site is not active.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Created TABLE(LayoutId bigint NOT NULL,LotType varchar(12) NOT NULL,LayoutMode varchar(12) NOT NULL);
  DECLARE @T TABLE(LotType varchar(12) NOT NULL,LayoutMode varchar(12) NOT NULL,MaxLen smallint NOT NULL);
  INSERT @T(LotType,LayoutMode,MaxLen)
  SELECT t.LotType,t.LayoutMode,CASE WHEN t.LayoutMode='GENERATED' THEN 60 ELSE 120 END
  FROM (VALUES('WIP','GENERATED'),('FG','GENERATED'),('RAW','EXTERNAL'),('PACK','EXTERNAL')) t(LotType,LayoutMode)
  WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout x WITH(UPDLOCK,HOLDLOCK) WHERE x.SiteCode=@SiteCode AND x.LotType=t.LotType);
  IF NOT EXISTS(SELECT 1 FROM @T) THROW 55772,N'Site already has a layout for every LotType; nothing to seed.',1;

  /* Insert as DRAFT, add segments, then promote: segments are immutable once the header is PUBLISHED. */
  INSERT MES.FVN_LotNoLayout(SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,EffectiveFrom,MaxLotLength,CreatedBy)
  OUTPUT inserted.LayoutId,inserted.LotType,inserted.LayoutMode INTO @Created(LayoutId,LotType,LayoutMode)
  SELECT @SiteCode,LotType,1,LayoutMode,'DRAFT',CONVERT(date,'19000101'),MaxLen,@Actor FROM @T;

  INSERT MES.FVN_LotNoLayoutSegment(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
  SELECT c.LayoutId,v.SequenceNo,v.SegmentCode,v.SegmentLength,v.ValueSource,v.SourceParameter,v.FormatCode,1
  FROM @Created c
  JOIN (VALUES
   (1,'DATE',6,'PRODUCTION_DATE',NULL,'YYMMDD'),
   (2,'ITEM',5,'ITEM_ID5',NULL,'ZERO_PAD'),
   (3,'SHIFT',1,'SHIFT_CODE_CHAR',N'CHAR_INDEX=1',NULL),
   (4,'GEAR',1,'SHIFT_CODE_CHAR',N'CHAR_INDEX=2',NULL),
   (5,'LINE',3,'PRODUCTION_LINE_CODE',NULL,NULL),
   (6,'MACHINE',4,'MACHINE_CODE4',NULL,NULL)
  ) v(SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode) ON c.LayoutMode='GENERATED';
  INSERT MES.FVN_LotNoLayoutSegment(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
  SELECT c.LayoutId,1,'EXTERNAL',0,'ORIGINAL_LOT',NULL,NULL,1 FROM @Created c WHERE c.LayoutMode='EXTERNAL';

  DECLARE @Id bigint;
  DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT LayoutId FROM @Created WHERE LayoutMode='GENERATED';
  OPEN cur; FETCH NEXT FROM cur INTO @Id;
  WHILE @@FETCH_STATUS=0
  BEGIN
   EXEC MES.usp_FVN_LotNoLayout_AssertPublishable @LayoutId=@Id;
   FETCH NEXT FROM cur INTO @Id;
  END;
  CLOSE cur; DEALLOCATE cur;

  UPDATE l SET LayoutStatus='PUBLISHED',PublishedBy=@Actor,PublishedAtUtc=SYSUTCDATETIME()
  FROM MES.FVN_LotNoLayout l JOIN @Created c ON c.LayoutId=l.LayoutId;
  INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
  SELECT LayoutId,'SEED',@Actor,N'V1 baseline seeded for a Site created after migration 163.' FROM @Created;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode WHERE SiteCode=@SiteCode)
   INSERT MES.FVN_SitePlantCode(SiteCode,PlantCode,IsActive,ModifiedBy,ModifiedAtUtc) VALUES(@SiteCode,NULL,1,@Actor,SYSUTCDATETIME());
  COMMIT TRANSACTION;
  SELECT c.LayoutId,c.LotType,c.LayoutMode FROM @Created c ORDER BY c.LotType;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

/* 3. Lifecycle procedures (text of 165/168 plus the changes listed in the header). */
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
  IF @MaxLotLength>60
      THROW 55761,N'GENERATED layouts are limited to 60 characters (MaxLotLength).',1;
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
  IF @EffectiveFrom<=CONVERT(date,GETDATE())
     AND @LayoutId=(SELECT TOP (1) r.LayoutId FROM MES.ufn_FVN_LotNoLayout_Resolve(@SiteCode,@LotType,CONVERT(date,GETDATE())) r)
   THROW 55760,N'Cannot retire the layout that is currently effective for this Site + LotType: the resolver would silently fall back to an older version. Publish a successor with a future EffectiveFrom, wait until it is effective, then retire this one.',1;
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
  DECLARE @LotType varchar(12),@Mode varchar(12),@EffectiveFrom date,@Max smallint,@Status varchar(12),@VersionNo int;
  SELECT @LotType=LotType,@Mode=LayoutMode,@EffectiveFrom=EffectiveFrom,@Max=MaxLotLength,@Status=LayoutStatus,@VersionNo=VersionNo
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
  IF @VersionNo>1 AND NOT EXISTS(SELECT 1 FROM (SELECT TOP (1) q.Db57LocalConfigReady,q.LegacyConsumersMigrated
                                 FROM MES.FVN_LotLayoutSiteReadiness q WHERE q.SiteCode=@SiteCode ORDER BY q.ReadinessId DESC) r
                                WHERE r.Db57LocalConfigReady=1 AND r.LegacyConsumersMigrated=1)
   THROW 55762,N'Layout version 2 or later cannot be published until the Site is confirmed ready (DB57 local configuration synchronised and legacy fixed-offset consumers migrated). Use MES.usp_FVN_LotLayoutReadiness_Set.',1;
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

/* 4. Layout assignment trigger (text of 163 with the AsOf date derived from the LOT when ManufacturedDate is NULL). */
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
 OUTER APPLY MES.ufn_FVN_LotNoLayout_Resolve(i.SiteCode,i.LotType,COALESCE(i.ManufacturedDate,CASE WHEN i.LotType IN('WIP','FG') THEN TRY_CONVERT(date,'20'+LEFT(i.LotNo,6),112) END,CONVERT(date,GETDATE()))) r
 WHERE r.LayoutId IS NULL;
 IF @Missing IS NOT NULL
  THROW 55637,N'No published internal LOT layout exists for this Site + LotType + date. LOT creation is blocked.',1;

 ;WITH Resolved AS
 (
  SELECT i.MaterialLotId,r.LayoutId,p.GearCode
  FROM inserted i
  CROSS APPLY MES.ufn_FVN_LotNoLayout_Resolve(i.SiteCode,i.LotType,COALESCE(i.ManufacturedDate,CASE WHEN i.LotType IN('WIP','FG') THEN TRY_CONVERT(date,'20'+LEFT(i.LotNo,6),112) END,CONVERT(date,GETDATE()))) r
  OUTER APPLY MES.ufn_FVN_LotNo_Read(r.LayoutId,i.LotNo) p
 )
 UPDATE ml SET LotLayoutId=x.LayoutId,GearCode=x.GearCode
 FROM MES.FVN_MaterialLot ml JOIN Resolved x ON x.MaterialLotId=ml.MaterialLotId
 WHERE ml.LotLayoutId IS NULL;
END;
GO

/* 5. Checksum + export for the DB57 local copy. Canonical text:
   Site|LotType|Version|Mode|EffectiveFrom(yyyy-mm-dd)|MaxLen then, per segment ordered by SequenceNo,
   #Seq:Code:Len:ValueSource:SourceParameter:FormatCode:IsRequired ; SHA2_256 over the nvarchar text, hex. */
IF OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Checksum',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNoLayout_Checksum;
GO
CREATE FUNCTION MES.ufn_FVN_LotNoLayout_Checksum(@LayoutId bigint)
RETURNS varchar(64)
AS
BEGIN
 DECLARE @c nvarchar(3500);
 SELECT @c=l.SiteCode+N'|'+l.LotType+N'|'+CONVERT(nvarchar(12),l.VersionNo)+N'|'+l.LayoutMode+N'|'
          +CONVERT(nvarchar(10),l.EffectiveFrom,120)+N'|'+CONVERT(nvarchar(6),l.MaxLotLength)
 FROM MES.FVN_LotNoLayout l WHERE l.LayoutId=@LayoutId;
 IF @c IS NULL RETURN NULL;
 SET @c=@c+ISNULL((SELECT N'#'+CONVERT(nvarchar(12),s.SequenceNo)+N':'+s.SegmentCode+N':'+CONVERT(nvarchar(6),s.SegmentLength)
                        +N':'+s.ValueSource+N':'+ISNULL(s.SourceParameter,N'')+N':'+ISNULL(s.FormatCode,N'')+N':'+CONVERT(nvarchar(1),s.IsRequired)
                   FROM MES.FVN_LotNoLayoutSegment s WHERE s.LayoutId=@LayoutId ORDER BY s.SequenceNo
                   FOR XML PATH(N''),TYPE).value('.','nvarchar(3000)'),N'');
 RETURN CONVERT(varchar(64),HASHBYTES('SHA2_256',@c),2);
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_ExportForDb57',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_ExportForDb57;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_ExportForDb57
 @SiteCode nvarchar(30)
AS
BEGIN
 SET NOCOUNT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 IF @SiteCode=N'' THROW 55773,N'SiteCode is required.',1;
 /* PUBLISHED and RETIRED: DB57 must still read LOTs that were created under a retired layout. DRAFT never leaves MES. */
 SELECT l.LayoutId,l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,l.EffectiveFrom,l.MaxLotLength,
        MES.ufn_FVN_LotNoLayout_Checksum(l.LayoutId) Checksum
 FROM MES.FVN_LotNoLayout l WHERE l.SiteCode=@SiteCode AND l.LayoutStatus IN('PUBLISHED','RETIRED')
 ORDER BY l.LotType,l.VersionNo;
 SELECT s.LayoutId,s.SequenceNo,s.SegmentCode,s.SegmentLength,s.ValueSource,s.SourceParameter,s.FormatCode,s.IsRequired
 FROM MES.FVN_LotNoLayoutSegment s JOIN MES.FVN_LotNoLayout l ON l.LayoutId=s.LayoutId
 WHERE l.SiteCode=@SiteCode AND l.LayoutStatus IN('PUBLISHED','RETIRED')
 ORDER BY s.LayoutId,s.SequenceNo;
END;
GO

/* 5b. Well-formedness check for the inline reader, which itself never rejects (SUBSTRING truncates silently).
   GENERATED: exact total segment width. EXTERNAL: 1..MaxLotLength. Used by diagnostics/admin checks; writers are unchanged. */
IF OBJECT_ID(N'MES.ufn_FVN_LotNo_IsWellFormed',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNo_IsWellFormed;
GO
CREATE FUNCTION MES.ufn_FVN_LotNo_IsWellFormed(@LayoutId bigint,@LotNo nvarchar(120))
RETURNS TABLE
AS
RETURN
(
 SELECT l.LayoutId,
        CONVERT(bit,CASE WHEN @LotNo IS NULL OR LEN(@LotNo)=0 THEN 0
                         WHEN l.LayoutMode='EXTERNAL' THEN CASE WHEN LEN(@LotNo)<=l.MaxLotLength THEN 1 ELSE 0 END
                         WHEN LEN(@LotNo)=(SELECT SUM(CONVERT(int,s.SegmentLength)) FROM MES.FVN_LotNoLayoutSegment s WHERE s.LayoutId=l.LayoutId) THEN 1
                         ELSE 0 END) IsWellFormed
 FROM MES.FVN_LotNoLayout l WHERE l.LayoutId=@LayoutId
);
GO

/* 6. Post-checks, then the ledger row (last). */
BEGIN TRY
 BEGIN TRANSACTION;
 IF OBJECT_ID(N'MES.FVN_LotLayoutSiteReadiness',N'U') IS NULL
  OR OBJECT_ID(N'MES.usp_FVN_LotLayoutReadiness_Set',N'P') IS NULL
  OR OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SeedSiteV1',N'P') IS NULL
  OR OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Checksum',N'FN') IS NULL
  OR OBJECT_ID(N'MES.usp_FVN_LotNoLayout_ExportForDb57',N'P') IS NULL
  OR OBJECT_ID(N'MES.ufn_FVN_LotNo_IsWellFormed',N'IF') IS NULL
  OR CHARINDEX(N'55760',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Retire',N'P')))=0
  OR CHARINDEX(N'55761',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SaveDraft',N'P')))=0
  OR CHARINDEX(N'55762',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish',N'P')))=0
  OR CHARINDEX(N'usp_FVN_LotNoLayout_AssertPublishable',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Publish',N'P')))=0
  OR CHARINDEX(N'TRY_CONVERT',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_MaterialLot_AssignLotNoLayout',N'TR')))=0
  THROW 55774,N'Post-check failed: migration 169 objects are not in their final shape. The ledger row was not written.',1;
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('169',N'LOT layout hardening: retire guard, SaveDraft 60 cap, V2/DB57 readiness gate, Site V1 seed, LOT-date layout assignment, DB57 export');
 COMMIT TRANSACTION;
 SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='169';
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
