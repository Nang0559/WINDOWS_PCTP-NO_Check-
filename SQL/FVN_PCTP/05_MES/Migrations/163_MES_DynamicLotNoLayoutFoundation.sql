/*
 Migration 163: dynamic internal LOT layout foundation.
 Apply after migration 162. SQL Server 2014 compatible (T-SQL feature baseline: SQL Server 2012+).
 Important: this is the INTERNAL MaterialLot.LotNo layout. It is separate from
 FVN_LotCodeRule / FVN_LotCodeRegistration (business/customer-facing ProductionLotCode).
 V1 preserves the existing production LOT byte-for-byte:
 YYMMDD(6) + ItemId5(5) + Shift(1) + Gear(1) + Line(3) + Machine(4) = 20.
 RAW/PACK are external-origin LOTs and use an OPAQUE/EXTERNAL layout; MES does not
 regenerate supplier LOTs. No DB57 dependency is introduced.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55630,N'Migration 163 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='162')
 THROW 55631,N'Apply migration 162 first.',1;
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_PCTPSite',N'U') IS NULL
 THROW 55632,N'Canonical LOT, production LOT, or Site table is missing.',1;
GO

IF OBJECT_ID(N'MES.FVN_LotNoLayout',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotNoLayout(
  LayoutId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotNoLayout PRIMARY KEY,
  SiteCode nvarchar(30) NOT NULL,
  LotType varchar(12) NOT NULL,
  VersionNo int NOT NULL,
  LayoutMode varchar(12) NOT NULL,
  LayoutStatus varchar(12) NOT NULL CONSTRAINT DF_FVN_LotNoLayout_Status DEFAULT('DRAFT'),
  EffectiveFrom date NOT NULL,
  MaxLotLength smallint NOT NULL CONSTRAINT DF_FVN_LotNoLayout_MaxLength DEFAULT(60),
  CreatedBy nvarchar(100) NOT NULL,
  CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LotNoLayout_Created DEFAULT(SYSUTCDATETIME()),
  PublishedBy nvarchar(100) NULL,
  PublishedAtUtc datetime2(3) NULL,
  RetiredBy nvarchar(100) NULL,
  RetiredAtUtc datetime2(3) NULL,
  CONSTRAINT FK_FVN_LotNoLayout_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
  CONSTRAINT UQ_FVN_LotNoLayout_Version UNIQUE(SiteCode,LotType,VersionNo),
  CONSTRAINT CK_FVN_LotNoLayout_Type CHECK(LotType IN('RAW','WIP','FG','PACK')),
  CONSTRAINT CK_FVN_LotNoLayout_Mode CHECK(LayoutMode IN('GENERATED','EXTERNAL')),
  CONSTRAINT CK_FVN_LotNoLayout_Status CHECK(LayoutStatus IN('DRAFT','PUBLISHED','RETIRED')),
  CONSTRAINT CK_FVN_LotNoLayout_MaxLength CHECK(MaxLotLength BETWEEN 1 AND 120)
 );
END;
GO
IF OBJECT_ID(N'MES.FVN_LotNoLayoutSegment',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotNoLayoutSegment(
  LayoutSegmentId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotNoLayoutSegment PRIMARY KEY,
  LayoutId bigint NOT NULL,
  SequenceNo int NOT NULL,
  SegmentCode varchar(30) NOT NULL,
  SegmentLength smallint NOT NULL,
  ValueSource varchar(40) NOT NULL,
  SourceParameter nvarchar(100) NULL,
  FormatCode varchar(20) NULL,
  IsRequired bit NOT NULL CONSTRAINT DF_FVN_LotNoLayoutSegment_Required DEFAULT(1),
  CONSTRAINT FK_FVN_LotNoLayoutSegment_Layout FOREIGN KEY(LayoutId) REFERENCES MES.FVN_LotNoLayout(LayoutId),
  CONSTRAINT UQ_FVN_LotNoLayoutSegment_Order UNIQUE(LayoutId,SequenceNo),
  CONSTRAINT UQ_FVN_LotNoLayoutSegment_Code UNIQUE(LayoutId,SegmentCode),
  CONSTRAINT CK_FVN_LotNoLayoutSegment_Order CHECK(SequenceNo>0),
  CONSTRAINT CK_FVN_LotNoLayoutSegment_Length CHECK(SegmentLength BETWEEN 0 AND 120),
  CONSTRAINT CK_FVN_LotNoLayoutSegment_Source CHECK(ValueSource IN
   ('PRODUCTION_DATE','ITEM_ID5','SHIFT_CODE_CHAR','SHIFT_CODE','GEAR_CODE',
    'PRODUCTION_LINE_CODE','MACHINE_CODE4','PRODUCTION_DEPARTMENT_CODE',
    'SITE_PLANT_CODE','LOT_PURPOSE_CODE','ORIGINAL_LOT'))
 );
END;
GO
IF OBJECT_ID(N'MES.FVN_SitePlantCode',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_SitePlantCode(
  SiteCode nvarchar(30) NOT NULL CONSTRAINT PK_FVN_SitePlantCode PRIMARY KEY,
  PlantCode char(2) NULL,
  IsActive bit NOT NULL CONSTRAINT DF_FVN_SitePlantCode_Active DEFAULT(1),
  ModifiedBy nvarchar(100) NULL,
  ModifiedAtUtc datetime2(3) NULL,
  CONSTRAINT FK_FVN_SitePlantCode_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
  CONSTRAINT CK_FVN_SitePlantCode_Code CHECK(PlantCode IS NULL OR PlantCode NOT LIKE '%[^A-Z0-9]%')
 );
 CREATE UNIQUE INDEX UX_FVN_SitePlantCode_Code ON MES.FVN_SitePlantCode(PlantCode) WHERE PlantCode IS NOT NULL;
END;
GO
IF OBJECT_ID(N'MES.FVN_LotNoLayoutAudit',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotNoLayoutAudit(
  AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_LotNoLayoutAudit PRIMARY KEY,
  LayoutId bigint NOT NULL,
  ActionCode varchar(12) NOT NULL,
  Actor nvarchar(100) NOT NULL,
  ActionAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LotNoLayoutAudit_At DEFAULT(SYSUTCDATETIME()),
  Detail nvarchar(1000) NULL,
  CONSTRAINT FK_FVN_LotNoLayoutAudit_Layout FOREIGN KEY(LayoutId) REFERENCES MES.FVN_LotNoLayout(LayoutId),
  CONSTRAINT CK_FVN_LotNoLayoutAudit_Action CHECK(ActionCode IN('SEED','SAVE','PUBLISH','RETIRE','BACKFILL'))
 );
END;
GO

/* Create one mapping row per Site; PlantCode remains NULL until an authorized admin assigns a real two-character code. */
INSERT MES.FVN_SitePlantCode(SiteCode,PlantCode,IsActive,ModifiedBy,ModifiedAtUtc)
SELECT s.SiteCode,NULL,1,N'MIGRATION-163',SYSUTCDATETIME()
FROM dbo.FVN_PCTPSite s
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_SitePlantCode p WHERE p.SiteCode=s.SiteCode);
GO

/* Seed only if no layout exists. V1 is a published compatibility baseline.
   RAW/PACK preserve source LOT strings; they are not forced into the production format. */
INSERT MES.FVN_LotNoLayout(SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,EffectiveFrom,MaxLotLength,CreatedBy,PublishedBy,PublishedAtUtc)
SELECT s.SiteCode,t.LotType,1,t.LayoutMode,'PUBLISHED',CONVERT(date,'19000101'),
       CASE WHEN t.LayoutMode='GENERATED' THEN 60 ELSE 120 END,
       N'MIGRATION-163',N'MIGRATION-163',SYSUTCDATETIME()
FROM dbo.FVN_PCTPSite s
CROSS JOIN (VALUES('WIP','GENERATED'),('FG','GENERATED'),('RAW','EXTERNAL'),('PACK','EXTERNAL')) t(LotType,LayoutMode)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayout x WHERE x.SiteCode=s.SiteCode AND x.LotType=t.LotType AND x.VersionNo=1);
GO
INSERT MES.FVN_LotNoLayoutSegment(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
SELECT l.LayoutId,v.SequenceNo,v.SegmentCode,v.SegmentLength,v.ValueSource,v.SourceParameter,v.FormatCode,1
FROM MES.FVN_LotNoLayout l
JOIN (VALUES
 (1,'DATE',6,'PRODUCTION_DATE',NULL,'YYMMDD'),
 (2,'ITEM',5,'ITEM_ID5',NULL,'ZERO_PAD'),
 (3,'SHIFT',1,'SHIFT_CODE_CHAR',N'CHAR_INDEX=1',NULL),
 (4,'GEAR',1,'SHIFT_CODE_CHAR',N'CHAR_INDEX=2',NULL),
 (5,'LINE',3,'PRODUCTION_LINE_CODE',NULL,NULL),
 (6,'MACHINE',4,'MACHINE_CODE4',NULL,NULL)
) v(SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode)
 ON l.LayoutMode='GENERATED' AND l.LotType IN('WIP','FG')
WHERE l.VersionNo=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment x WHERE x.LayoutId=l.LayoutId);
GO
INSERT MES.FVN_LotNoLayoutSegment(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
SELECT l.LayoutId,1,'EXTERNAL',0,'ORIGINAL_LOT',NULL,NULL,1
FROM MES.FVN_LotNoLayout l
WHERE l.LayoutMode='EXTERNAL' AND l.VersionNo=1
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment x WHERE x.LayoutId=l.LayoutId);
GO

/* Publish-time structural guard. Date-first and one Gear are mandatory for generated
   production layouts; external supplier layouts use one opaque segment instead. */
IF EXISTS(
 SELECT l.LayoutId
 FROM MES.FVN_LotNoLayout l
 LEFT JOIN MES.FVN_LotNoLayoutSegment d ON d.LayoutId=l.LayoutId AND d.SegmentCode='DATE'
 LEFT JOIN MES.FVN_LotNoLayoutSegment g ON g.LayoutId=l.LayoutId AND g.SegmentCode='GEAR'
 LEFT JOIN MES.FVN_LotNoLayoutSegment e ON e.LayoutId=l.LayoutId AND e.SegmentCode='EXTERNAL'
 WHERE l.VersionNo=1 AND
 ((l.LayoutMode='GENERATED' AND (d.SequenceNo<>1 OR d.SegmentLength<>6 OR g.LayoutSegmentId IS NULL))
  OR (l.LayoutMode='EXTERNAL' AND (e.LayoutSegmentId IS NULL OR (SELECT COUNT(*) FROM MES.FVN_LotNoLayoutSegment z WHERE z.LayoutId=l.LayoutId)<>1)))
) THROW 55633,N'Seeded LOT layout V1 does not satisfy its structural contract.',1;
GO

/* Immutable segments once a layout has been published or retired. */
IF OBJECT_ID(N'MES.tr_FVN_LotNoLayoutSegment_Immutable',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_LotNoLayoutSegment_Immutable;
GO
CREATE TRIGGER MES.tr_FVN_LotNoLayoutSegment_Immutable ON MES.FVN_LotNoLayoutSegment
AFTER INSERT,UPDATE,DELETE
AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(
  SELECT 1 FROM (
   SELECT LayoutId FROM inserted UNION SELECT LayoutId FROM deleted
  ) x JOIN MES.FVN_LotNoLayout l ON l.LayoutId=x.LayoutId
  WHERE l.LayoutStatus<>'DRAFT'
 )
 BEGIN
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW 55634,N'Published/retired LOT layout segments are immutable. Create a new version.',1;
 END;
END;
GO

/* Canonical LOT stores the exact layout and Gear snapshot used at birth. */
IF COL_LENGTH(N'MES.FVN_MaterialLot',N'LotLayoutId') IS NULL
 ALTER TABLE MES.FVN_MaterialLot ADD LotLayoutId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_MaterialLot',N'GearCode') IS NULL
 ALTER TABLE MES.FVN_MaterialLot ADD GearCode nvarchar(20) NULL;
GO
IF COL_LENGTH(N'MES.FVN_ProductionLot',N'LotLayoutId') IS NULL
 ALTER TABLE MES.FVN_ProductionLot ADD LotLayoutId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_ProductionLot',N'GearCode') IS NULL
 ALTER TABLE MES.FVN_ProductionLot ADD GearCode nvarchar(20) NULL;
GO
UPDATE ml SET LotLayoutId=l.LayoutId,
 GearCode=CASE WHEN ml.LotType IN('WIP','FG') AND LEN(ml.LotNo)>=13 THEN SUBSTRING(ml.LotNo,13,1) ELSE NULL END
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_LotNoLayout l ON l.SiteCode=ml.SiteCode AND l.LotType=ml.LotType AND l.VersionNo=1
WHERE ml.LotLayoutId IS NULL;
GO
UPDATE pl SET LotLayoutId=ml.LotLayoutId,GearCode=ml.GearCode
FROM MES.FVN_ProductionLot pl JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
WHERE pl.LotLayoutId IS NULL;
GO
IF EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE LotLayoutId IS NULL)
 THROW 55635,N'Backfill failed: some canonical LOTs have no V1 layout. Resolve missing Site/LotType layouts before continuing.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLot WHERE LotLayoutId IS NULL)
 THROW 55636,N'Backfill failed: some production LOTs have no layout.',1;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_MaterialLot_LotNoLayout')
 ALTER TABLE MES.FVN_MaterialLot ADD CONSTRAINT FK_FVN_MaterialLot_LotNoLayout FOREIGN KEY(LotLayoutId) REFERENCES MES.FVN_LotNoLayout(LayoutId);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ProductionLot_LotNoLayout')
 ALTER TABLE MES.FVN_ProductionLot ADD CONSTRAINT FK_FVN_ProductionLot_LotNoLayout FOREIGN KEY(LotLayoutId) REFERENCES MES.FVN_LotNoLayout(LayoutId);
GO
/* Keep the new columns nullable until migration 164 switches every canonical LOT writer.
   This avoids breaking existing RAW/PACK/production insert paths during the compatibility phase. */
GO
INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
SELECT LayoutId,'SEED',N'MIGRATION-163',N'Published V1 compatibility layout seeded by migration 163.'
FROM MES.FVN_LotNoLayout l
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutAudit a WHERE a.LayoutId=l.LayoutId AND a.ActionCode='SEED');
INSERT MES.FVN_LotNoLayoutAudit(LayoutId,ActionCode,Actor,Detail)
SELECT DISTINCT LotLayoutId,'BACKFILL',N'MIGRATION-163',N'Canonical MaterialLot/ProductionLot assigned V1 LayoutId and GearCode.'
FROM MES.FVN_MaterialLot ml
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutAudit a WHERE a.LayoutId=ml.LotLayoutId AND a.ActionCode='BACKFILL');
GO

/* Inline resolver: caller must provide Site + LotType + business date. */
IF OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Resolve',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNoLayout_Resolve;
GO
CREATE FUNCTION MES.ufn_FVN_LotNoLayout_Resolve(@SiteCode nvarchar(30),@LotType varchar(12),@AsOf date)
RETURNS TABLE
AS
RETURN
(
 SELECT TOP(1) l.LayoutId,l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,
        l.EffectiveFrom,l.MaxLotLength
 FROM MES.FVN_LotNoLayout l
 WHERE l.SiteCode=@SiteCode AND l.LotType=@LotType AND l.LayoutStatus='PUBLISHED'
   AND l.EffectiveFrom<=@AsOf
 ORDER BY l.EffectiveFrom DESC,l.VersionNo DESC
);
GO

/* Inline segment reader. It uses the persisted LayoutId, never guesses layout from LOT text. */
IF OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNo_ReadSegments;
GO
CREATE FUNCTION MES.ufn_FVN_LotNo_ReadSegments(@LayoutId bigint,@LotNo nvarchar(120))
RETURNS TABLE
AS
RETURN
(
 SELECT s.LayoutId,s.SequenceNo,s.SegmentCode,s.ValueSource,s.SourceParameter,
        CASE WHEN l.LayoutMode='EXTERNAL' THEN 1
             ELSE CONVERT(int,1+SUM(s.SegmentLength) OVER(PARTITION BY s.LayoutId ORDER BY s.SequenceNo ROWS UNBOUNDED PRECEDING)-s.SegmentLength) END StartPosition,
        s.SegmentLength,
        CASE WHEN l.LayoutMode='EXTERNAL' THEN @LotNo
             WHEN s.SegmentLength>0 THEN SUBSTRING(@LotNo,
                CONVERT(int,1+SUM(s.SegmentLength) OVER(PARTITION BY s.LayoutId ORDER BY s.SequenceNo ROWS UNBOUNDED PRECEDING)-s.SegmentLength),
                s.SegmentLength)
             ELSE N'' END SegmentValue
 FROM MES.FVN_LotNoLayoutSegment s
 JOIN MES.FVN_LotNoLayout l ON l.LayoutId=s.LayoutId
 WHERE s.LayoutId=@LayoutId AND @LotNo IS NOT NULL
);
GO

/* Convenience projection for stable fields. Extension segments remain available
   losslessly from ufn_FVN_LotNo_ReadSegments. */
IF OBJECT_ID(N'MES.ufn_FVN_LotNo_Read',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_LotNo_Read;
GO
CREATE FUNCTION MES.ufn_FVN_LotNo_Read(@LayoutId bigint,@LotNo nvarchar(120))
RETURNS TABLE
AS
RETURN
(
 SELECT @LayoutId LayoutId,LEN(@LotNo) LotNoLength,
  MAX(CASE WHEN SegmentCode='DATE' THEN SegmentValue END) DateCode,
  MAX(CASE WHEN SegmentCode='ITEM' THEN SegmentValue END) ItemCode,
  MAX(CASE WHEN SegmentCode='SHIFT' THEN SegmentValue END) ShiftCode,
  MAX(CASE WHEN SegmentCode='GEAR' THEN SegmentValue END) GearCode,
  MAX(CASE WHEN SegmentCode='LINE' THEN SegmentValue END) LineCode,
  MAX(CASE WHEN SegmentCode='DEPT' THEN SegmentValue END) DepartmentCode,
  MAX(CASE WHEN SegmentCode='MACHINE' THEN SegmentValue END) MachineCode,
  MAX(CASE WHEN SegmentCode='PLANT' THEN SegmentValue END) PlantCode,
  MAX(CASE WHEN SegmentCode='EXTERNAL' THEN SegmentValue END) ExternalLotNo
 FROM MES.ufn_FVN_LotNo_ReadSegments(@LayoutId,@LotNo)
);
GO
/* Keep every newly born canonical LOT tied to its effective layout, including legacy writers.
   The trigger is a compatibility bridge; production creation will pass the resolved LayoutId explicitly
   in the later generator cutover. */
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
IF OBJECT_ID(N'MES.tr_FVN_ProductionLot_CopyLotNoLayout',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ProductionLot_CopyLotNoLayout;
GO
CREATE TRIGGER MES.tr_FVN_ProductionLot_CopyLotNoLayout ON MES.FVN_ProductionLot
AFTER INSERT
AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted i JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=i.MaterialLotId WHERE ml.LotLayoutId IS NULL)
  THROW 55638,N'Production LOT has no canonical MaterialLot LayoutId.',1;
 UPDATE pl SET LotLayoutId=ml.LotLayoutId,GearCode=ml.GearCode
 FROM MES.FVN_ProductionLot pl
 JOIN inserted i ON i.ProductionLotId=pl.ProductionLotId
 JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=i.MaterialLotId
 WHERE pl.LotLayoutId IS NULL;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='163')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('163',N'Dynamic internal LOT layout foundation, V1 seed, canonical LayoutId/GearCode and inline readers');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='163';
GO
