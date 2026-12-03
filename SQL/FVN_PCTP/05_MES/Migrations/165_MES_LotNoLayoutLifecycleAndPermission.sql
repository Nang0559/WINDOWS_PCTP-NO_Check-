/*
 Migration 165: controlled lifecycle and authorization catalog for internal LOT layouts.
 Published layout versions are immutable. New versions can only take effect in the future.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55670,N'Migration 165 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='164')
 THROW 55671,N'Apply migration 164 first.',1;
GO

/* A published/retired layout header is immutable except for the explicit PUBLISHED -> RETIRED transition. */
IF OBJECT_ID(N'MES.tr_FVN_LotNoLayout_HeaderImmutable',N'TR') IS NOT NULL
 DROP TRIGGER MES.tr_FVN_LotNoLayout_HeaderImmutable;
GO
CREATE TRIGGER MES.tr_FVN_LotNoLayout_HeaderImmutable ON MES.FVN_LotNoLayout
AFTER UPDATE,DELETE
AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM deleted d WHERE d.LayoutStatus<>'DRAFT'
           AND NOT EXISTS(SELECT 1 FROM inserted i WHERE i.LayoutId=d.LayoutId))
  THROW 55672,N'Published/retired LOT layout headers cannot be deleted.',1;
 IF EXISTS
 (
  SELECT 1
  FROM inserted i JOIN deleted d ON d.LayoutId=i.LayoutId
  WHERE d.LayoutStatus<>'DRAFT'
    AND
    (
      i.SiteCode<>d.SiteCode OR i.LotType<>d.LotType OR i.VersionNo<>d.VersionNo
      OR i.LayoutMode<>d.LayoutMode OR i.EffectiveFrom<>d.EffectiveFrom
      OR i.MaxLotLength<>d.MaxLotLength OR i.CreatedBy<>d.CreatedBy
      OR i.CreatedAtUtc<>d.CreatedAtUtc
      OR (d.LayoutStatus='RETIRED' AND
          (i.LayoutStatus<>d.LayoutStatus OR ISNULL(i.PublishedBy,N'')<>ISNULL(d.PublishedBy,N'')
           OR ISNULL(i.PublishedAtUtc,CONVERT(datetime2(3),'19000101'))<>ISNULL(d.PublishedAtUtc,CONVERT(datetime2(3),'19000101'))
           OR ISNULL(i.RetiredBy,N'')<>ISNULL(d.RetiredBy,N'')
           OR ISNULL(i.RetiredAtUtc,CONVERT(datetime2(3),'19000101'))<>ISNULL(d.RetiredAtUtc,CONVERT(datetime2(3),'19000101'))))
      OR (d.LayoutStatus='PUBLISHED' AND i.LayoutStatus NOT IN('PUBLISHED','RETIRED'))
      OR (d.LayoutStatus='PUBLISHED' AND
          (ISNULL(i.PublishedBy,N'')<>ISNULL(d.PublishedBy,N'')
           OR ISNULL(i.PublishedAtUtc,CONVERT(datetime2(3),'19000101'))<>ISNULL(d.PublishedAtUtc,CONVERT(datetime2(3),'19000101'))))
      OR (d.LayoutStatus='PUBLISHED' AND i.LayoutStatus='PUBLISHED'
          AND (ISNULL(i.RetiredBy,N'')<>ISNULL(d.RetiredBy,N'')
           OR ISNULL(i.RetiredAtUtc,CONVERT(datetime2(3),'19000101'))<>ISNULL(d.RetiredAtUtc,CONVERT(datetime2(3),'19000101'))))
      OR (i.LayoutStatus='PUBLISHED' AND d.LayoutStatus<>'PUBLISHED'
          AND (i.PublishedBy IS NULL OR i.PublishedAtUtc IS NULL))
      OR (i.LayoutStatus='RETIRED' AND (i.RetiredBy IS NULL OR i.RetiredAtUtc IS NULL))
    )
 )
  THROW 55672,N'Published/retired LOT layout definitions are immutable. Create a new DRAFT version.',1;
END;
GO

/* Own function permission; inherit current map-center VIEW/EDIT grants and Site scopes. */
IF OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NOT NULL
 AND OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NOT NULL
BEGIN
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='MES.LOT_NO_LAYOUT')
   INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,ParentFunctionCode,SortOrder,IsActive)
   VALUES('MES.LOT_NO_LAYOUT','MES',N'Cấu hình cấu trúc LOT nội bộ','MES.IFS_MAP_CENTER',88,1);

  INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
  SELECT r.RoleId,'MES.LOT_NO_LAYOUT',a.ActionCode,1
  FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a
  WHERE r.RoleCode='SYSTEM_ADMIN'
    AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission p
                   WHERE p.RoleId=r.RoleId AND p.FunctionCode='MES.LOT_NO_LAYOUT' AND p.ActionCode=a.ActionCode);

  INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
  SELECT p.RoleId,'MES.LOT_NO_LAYOUT',p.ActionCode,p.IsAllowed
  FROM SEC.RoleFunctionPermission p
  WHERE p.FunctionCode='MES.IFS_MAP_CENTER' AND p.ActionCode IN('VIEW','EDIT')
    AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x
                   WHERE x.RoleId=p.RoleId AND x.FunctionCode='MES.LOT_NO_LAYOUT' AND x.ActionCode=p.ActionCode);

  IF OBJECT_ID(N'SEC.RoleDataScope',N'U') IS NOT NULL
   INSERT SEC.RoleDataScope(RoleId,FunctionCode,ScopeType,ScopeValue,SiteCode,IsAllowed)
   SELECT s.RoleId,'MES.LOT_NO_LAYOUT',s.ScopeType,s.ScopeValue,s.SiteCode,s.IsAllowed
   FROM SEC.RoleDataScope s
   WHERE s.FunctionCode='MES.IFS_MAP_CENTER'
    AND NOT EXISTS(SELECT 1 FROM SEC.RoleDataScope x WHERE x.RoleId=s.RoleId
      AND x.FunctionCode='MES.LOT_NO_LAYOUT' AND x.ScopeType=s.ScopeType
      AND x.ScopeValue=s.ScopeValue AND ISNULL(x.SiteCode,N'')=ISNULL(s.SiteCode,N''));

  IF OBJECT_ID(N'SEC.UserDataScope',N'U') IS NOT NULL
   INSERT SEC.UserDataScope(UserId,FunctionCode,ScopeType,ScopeValue,SiteCode,IsAllowed)
   SELECT s.UserId,'MES.LOT_NO_LAYOUT',s.ScopeType,s.ScopeValue,s.SiteCode,s.IsAllowed
   FROM SEC.UserDataScope s
   WHERE s.FunctionCode='MES.IFS_MAP_CENTER'
    AND NOT EXISTS(SELECT 1 FROM SEC.UserDataScope x WHERE x.UserId=s.UserId
      AND x.FunctionCode='MES.LOT_NO_LAYOUT' AND x.ScopeType=s.ScopeType
      AND x.ScopeValue=s.ScopeValue AND ISNULL(x.SiteCode,N'')=ISNULL(s.SiteCode,N''));
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

/* Return layout headers/segments for the authorized Site; the application enforces VIEW + SITE scope. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_List',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_List;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_List
 @SiteCode nvarchar(30)
AS
BEGIN
 SET NOCOUNT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 IF @SiteCode=N'' THROW 55673,N'SiteCode is required.',1;
 SELECT LayoutId,SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,EffectiveFrom,MaxLotLength,
        CreatedBy,CreatedAtUtc,PublishedBy,PublishedAtUtc,RetiredBy,RetiredAtUtc
 FROM MES.FVN_LotNoLayout WHERE SiteCode=@SiteCode
 ORDER BY LotType,VersionNo DESC;
 SELECT l.LayoutId,s.LayoutSegmentId,s.SequenceNo,s.SegmentCode,s.SegmentLength,s.ValueSource,
        s.SourceParameter,s.FormatCode,s.IsRequired
 FROM MES.FVN_LotNoLayout l JOIN MES.FVN_LotNoLayoutSegment s ON s.LayoutId=l.LayoutId
 WHERE l.SiteCode=@SiteCode
 ORDER BY l.LotType,l.VersionNo DESC,s.SequenceNo;
 SELECT SiteCode,PlantCode,IsActive,ModifiedBy,ModifiedAtUtc
 FROM MES.FVN_SitePlantCode WHERE SiteCode=@SiteCode;
END;
GO

/* Save or replace a DRAFT version and its ordered segment definition. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_SaveDraft',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_SaveDraft;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_SaveDraft
 @SiteCode nvarchar(30),
 @LotType varchar(12),
 @LayoutId bigint=NULL,
 @LayoutMode varchar(12),
 @EffectiveFrom date,
 @MaxLotLength smallint,
 @SegmentsJson nvarchar(max),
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
 IF ISJSON(@SegmentsJson)<>1 THROW 55676,N'SegmentsJson must be a JSON array.',1;

 DECLARE @Segments TABLE
 (
  SequenceNo int NOT NULL,SegmentCode varchar(30) NOT NULL,SegmentLength smallint NOT NULL,
  ValueSource varchar(40) NOT NULL,SourceParameter nvarchar(100) NULL,FormatCode varchar(20) NULL,IsRequired bit NOT NULL
 );
 INSERT @Segments(SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
 SELECT SequenceNo,UPPER(LTRIM(RTRIM(SegmentCode))),SegmentLength,UPPER(LTRIM(RTRIM(ValueSource))),
        SourceParameter,FormatCode,ISNULL(IsRequired,1)
 FROM OPENJSON(@SegmentsJson)
 WITH
 (
  SequenceNo int '$.SequenceNo',
  SegmentCode varchar(30) '$.SegmentCode',
  SegmentLength smallint '$.SegmentLength',
  ValueSource varchar(40) '$.ValueSource',
  SourceParameter nvarchar(100) '$.SourceParameter',
  FormatCode varchar(20) '$.FormatCode',
  IsRequired bit '$.IsRequired'
 );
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

/* Preview is read-only: return the exact segment offsets and parsed values for a sample LOT.
   The C# layout renderer can also preview a candidate string from the sample source values. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Preview',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_Preview;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_Preview
 @SiteCode nvarchar(30),@LayoutId bigint,@SampleLotNo nvarchar(120)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout WHERE LayoutId=@LayoutId AND SiteCode=@SiteCode)
  THROW 55689,N'Layout does not belong to the selected Site.',1;
 SELECT l.LayoutId,l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,
        l.MaxLotLength,LEN(@SampleLotNo) SampleLength,
        CASE WHEN l.LayoutMode='EXTERNAL' THEN 'OPAQUE'
             WHEN LEN(@SampleLotNo)=SUM(CONVERT(int,s.SegmentLength)) THEN 'MATCH'
             ELSE 'LENGTH_MISMATCH' END PreviewStatus
 FROM MES.FVN_LotNoLayout l JOIN MES.FVN_LotNoLayoutSegment s ON s.LayoutId=l.LayoutId
 WHERE l.LayoutId=@LayoutId
 GROUP BY l.LayoutId,l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,l.MaxLotLength;
 SELECT SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,
        StartPosition,SegmentValue
 FROM MES.ufn_FVN_LotNo_ReadSegments(@LayoutId,@SampleLotNo)
 ORDER BY SequenceNo;
END;
GO

/* Publish only into the future. This prevents a layout revision from reinterpreting old LOTs. */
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
   IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource='SITE_PLANT_CODE')
    AND NOT EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode WHERE SiteCode=@SiteCode AND IsActive=1 AND PlantCode IS NOT NULL)
    THROW 55697,N'Configure the two-character PlantCode for this Site before publishing this layout.',1;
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

/* Site PlantCode is independent of SiteCode and can be assigned only through this audited command. */
IF OBJECT_ID(N'MES.usp_FVN_SitePlantCode_Save',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_SitePlantCode_Save;
GO
CREATE PROCEDURE MES.usp_FVN_SitePlantCode_Save
 @SiteCode nvarchar(30),@PlantCode char(2),@IsActive bit,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @PlantCode=UPPER(LTRIM(RTRIM(ISNULL(@PlantCode,''))));
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @SiteCode=N'' OR LEN(@PlantCode)<>2 OR @PlantCode LIKE '%[^A-Z0-9]%' OR @IsActive IS NULL OR @Actor IS NULL
  THROW 55702,N'SiteCode, two-character alphanumeric PlantCode, active status and Actor are required.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  IF EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode WITH(UPDLOCK,HOLDLOCK)
            WHERE PlantCode=@PlantCode AND SiteCode<>@SiteCode)
   THROW 55703,N'PlantCode is already assigned to another Site.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode WHERE SiteCode=@SiteCode)
   UPDATE MES.FVN_SitePlantCode SET PlantCode=@PlantCode,IsActive=@IsActive,
     ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE SiteCode=@SiteCode;
  ELSE
   INSERT MES.FVN_SitePlantCode(SiteCode,PlantCode,IsActive,ModifiedBy,ModifiedAtUtc)
   VALUES(@SiteCode,@PlantCode,@IsActive,@Actor,SYSUTCDATETIME());
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO

/* Impact check before a new layout is published: current canonical LOT and on-hand/reserved stock by persisted GearCode. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Impact',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotNoLayout_Impact;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_Impact
 @SiteCode nvarchar(30),@LotType varchar(12)
AS
BEGIN
 SET NOCOUNT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @LotType=UPPER(LTRIM(RTRIM(ISNULL(@LotType,''))));
 IF @SiteCode=N'' OR @LotType NOT IN('RAW','WIP','FG','PACK')
  THROW 55704,N'SiteCode and valid LotType are required for layout impact check.',1;

 SELECT ml.LotLayoutId,l.VersionNo,ml.GearCode,
        COUNT(DISTINCT ml.MaterialLotId) LotCount,
        COUNT(DISTINCT ml.PartNo) PartCount,
        COUNT(DISTINCT CASE WHEN pl.ProductionLotId IS NOT NULL THEN ml.MaterialLotId END) ProductionLotCount,
        SUM(ISNULL(b.OnHandQty,0)) OnHandQty,
        SUM(ISNULL(b.ReservedQty,0)) ReservedQty,
        SUM(ISNULL(b.OnHandQty,0)-ISNULL(b.ReservedQty,0)) AvailableQty
 FROM MES.FVN_MaterialLot ml
 LEFT JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
 LEFT JOIN MES.FVN_ProductionLot pl ON pl.MaterialLotId=ml.MaterialLotId
 LEFT JOIN MES.FVN_InventoryBalance b
   ON b.SiteCode=ml.SiteCode AND b.PartNo=ml.PartNo AND b.MaterialLotId=ml.MaterialLotId
 WHERE ml.SiteCode=@SiteCode AND ml.LotType=@LotType
 GROUP BY ml.LotLayoutId,l.VersionNo,ml.GearCode
 ORDER BY l.VersionNo,ml.GearCode;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='165')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('165',N'Internal LOT layout draft/publish/retire lifecycle, permission catalog, PlantCode maintenance');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='165';
GO
