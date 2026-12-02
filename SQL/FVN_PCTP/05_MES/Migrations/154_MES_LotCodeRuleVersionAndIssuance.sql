/* Migration 154: versioned business LOT codes; MaterialLotId + internal LotNo remain canonical.
   Apply after 129. SQL Server 2016+. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55460,N'Migration 154 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='129')
 THROW 55461,N'Apply migration 129 first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='120')
 THROW 55484,N'Apply migration 120 (production LOT machine map) first.',1;
IF OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionOrder',N'U') IS NULL
 THROW 55485,N'Production LOT/order tables are required.',1;
IF OBJECT_ID(N'MES.FVN_ProductionLotMachineCodeMap',N'U') IS NULL
 THROW 55486,N'MES.FVN_ProductionLotMachineCodeMap is required.',1;
GO
IF OBJECT_ID(N'MES.FVN_LotCodeRule',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotCodeRule(
  RuleId bigint IDENTITY PRIMARY KEY,SiteCode nvarchar(30) NOT NULL,LotType varchar(12) NOT NULL,
  PartNo nvarchar(100) NULL,RuleCode nvarchar(50) NOT NULL,RuleName nvarchar(150) NOT NULL,
  IsEnabled bit NOT NULL CONSTRAINT DF_FVN_LotRule_Enabled DEFAULT(1),
  CreatedBy nvarchar(100) NOT NULL,CreatedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
  ModifiedBy nvarchar(100) NULL,ModifiedAtUtc datetime2(3) NULL,
  CONSTRAINT FK_FVN_LotRule_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
  CONSTRAINT CK_FVN_LotRule_Type CHECK(LotType IN('RAW','WIP','FG','PACK')));
 CREATE UNIQUE INDEX UX_FVN_LotRule_Code ON MES.FVN_LotCodeRule(SiteCode,RuleCode);
END;
GO
IF OBJECT_ID(N'MES.FVN_LotCodeRuleVersion',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotCodeRuleVersion(
  RuleVersionId bigint IDENTITY PRIMARY KEY,RuleId bigint NOT NULL,VersionNo int NOT NULL,
  RuleStatus varchar(12) NOT NULL DEFAULT('DRAFT'),FormatTemplate nvarchar(300) NOT NULL,
  DateFormat varchar(12) NOT NULL DEFAULT('ddMMyy'),SequenceWidth tinyint NOT NULL DEFAULT(1),
  SequenceReset varchar(24) NOT NULL DEFAULT('DAILY'),EffectiveFrom date NOT NULL,
  PublishedAtUtc datetime2(3) NULL,PublishedBy nvarchar(100) NULL,
  CreatedBy nvarchar(100) NOT NULL,CreatedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
  ModifiedBy nvarchar(100) NULL,ModifiedAtUtc datetime2(3) NULL,
  CONSTRAINT FK_FVN_LotRuleVersion_Rule FOREIGN KEY(RuleId) REFERENCES MES.FVN_LotCodeRule(RuleId),
  CONSTRAINT UQ_FVN_LotRuleVersion_No UNIQUE(RuleId,VersionNo),
  CONSTRAINT CK_FVN_LotRuleVersion_Status CHECK(RuleStatus IN('DRAFT','PUBLISHED','RETIRED')),
  CONSTRAINT CK_FVN_LotRuleVersion_Date CHECK(DateFormat IN('ddMMyy','yyMMdd','yyyyMMdd','MMddyy')),
  CONSTRAINT CK_FVN_LotRuleVersion_Width CHECK(SequenceWidth BETWEEN 1 AND 8),
  CONSTRAINT CK_FVN_LotRuleVersion_Reset CHECK(SequenceReset IN('DAILY','DAILY_SHIFT','DAILY_MACHINE','DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE','GLOBAL')));
END;
GO
IF OBJECT_ID(N'MES.FVN_LotCodeSequence',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotCodeSequence(
  RuleVersionId bigint NOT NULL,SequenceDate date NOT NULL,ScopeKey nvarchar(300) NOT NULL,
  LastValue bigint NOT NULL,ModifiedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
  CONSTRAINT PK_FVN_LotCodeSequence PRIMARY KEY(RuleVersionId,SequenceDate,ScopeKey),
  CONSTRAINT FK_FVN_LotCodeSequence_Version FOREIGN KEY(RuleVersionId) REFERENCES MES.FVN_LotCodeRuleVersion(RuleVersionId));
END;
GO
IF OBJECT_ID(N'MES.FVN_LotCodeRegistration',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_LotCodeRegistration(
  LotCodeRegistrationId bigint IDENTITY PRIMARY KEY,SiteCode nvarchar(30) NOT NULL,PartNo nvarchar(100) NOT NULL,
  MaterialLotId bigint NOT NULL,InternalLotNo nvarchar(120) NOT NULL,LotType varchar(12) NOT NULL,
  RuleId bigint NOT NULL,RuleVersionId bigint NOT NULL,ProductionLotCode nvarchar(120) NOT NULL,
  RequestDate date NOT NULL,ShiftCode nvarchar(20) NULL,MachineCode nvarchar(40) NULL,
  LotPurposeCode varchar(3) NULL,SequenceNo bigint NOT NULL,RegisteredBy nvarchar(100) NOT NULL,
  RegisteredAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
  CONSTRAINT FK_FVN_LotCodeReg_MaterialLot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
  CONSTRAINT FK_FVN_LotCodeReg_Rule FOREIGN KEY(RuleId) REFERENCES MES.FVN_LotCodeRule(RuleId),
  CONSTRAINT FK_FVN_LotCodeReg_Version FOREIGN KEY(RuleVersionId) REFERENCES MES.FVN_LotCodeRuleVersion(RuleVersionId),
  CONSTRAINT UQ_FVN_LotCodeReg_Lot UNIQUE(MaterialLotId),
  CONSTRAINT UQ_FVN_LotCodeReg_Code UNIQUE(SiteCode,ProductionLotCode));
END;
GO
IF COL_LENGTH(N'MES.FVN_ProductionLot',N'LotPurposeCode') IS NULL
BEGIN
 ALTER TABLE MES.FVN_ProductionLot ADD LotPurposeCode varchar(3) NOT NULL
  CONSTRAINT DF_FVN_ProductionLot_LotPurposeCode DEFAULT('1') WITH VALUES;
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_ProductionLot_LotPurposeCode'
              AND parent_object_id=OBJECT_ID(N'MES.FVN_ProductionLot'))
 ALTER TABLE MES.FVN_ProductionLot ADD CONSTRAINT CK_FVN_ProductionLot_LotPurposeCode
  CHECK(LotPurposeCode IN('1','2','3'));
GO

IF OBJECT_ID(N'MES.vw_FVN_LotCodeRuleAdmin',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotCodeRuleAdmin;
GO
CREATE VIEW MES.vw_FVN_LotCodeRuleAdmin AS
SELECT r.SiteCode,r.RuleId,r.LotType,r.PartNo,r.RuleCode,r.RuleName,r.IsEnabled,
 v.RuleVersionId,v.VersionNo,v.RuleStatus,v.FormatTemplate,v.DateFormat,v.SequenceWidth,
 v.SequenceReset,v.EffectiveFrom,v.PublishedAtUtc,v.PublishedBy
FROM MES.FVN_LotCodeRule r LEFT JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId WHERE r.IsEnabled=1;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_SaveDraft',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft
 @SiteCode nvarchar(30),@RuleId bigint=NULL,@RuleVersionId bigint=NULL,@LotType varchar(12),
 @PartNo nvarchar(100)=NULL,@RuleCode nvarchar(50),@RuleName nvarchar(150),@FormatTemplate nvarchar(300),
 @DateFormat varchar(12)='ddMMyy',@SequenceWidth tinyint=1,@SequenceReset varchar(24)='DAILY',
 @EffectiveFrom date=NULL,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N''),
 @RuleCode=NULLIF(LTRIM(RTRIM(@RuleCode)),N''),@RuleName=NULLIF(LTRIM(RTRIM(@RuleName)),N''),
 @FormatTemplate=NULLIF(LTRIM(RTRIM(@FormatTemplate)),N''),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 SET @LotType=UPPER(LTRIM(RTRIM(ISNULL(@LotType,''))));
 IF @SiteCode=N'' OR @RuleCode IS NULL OR @RuleName IS NULL OR @FormatTemplate IS NULL OR @Actor IS NULL
  THROW 55462,N'Required rule fields are missing.',1;
 IF @LotType NOT IN('RAW','WIP','FG','PACK') OR @DateFormat NOT IN('ddMMyy','yyMMdd','yyyyMMdd','MMddyy')
  THROW 55463,N'Invalid LotType or DateFormat.',1;
 IF @SequenceWidth NOT BETWEEN 1 AND 8 OR @SequenceReset NOT IN('DAILY','DAILY_SHIFT','DAILY_MACHINE','DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE','GLOBAL')
  THROW 55464,N'Invalid sequence width/reset scope.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
  THROW 55465,N'Site is not active.',1;
 IF @PartNo IS NOT NULL AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
  THROW 55466,N'PartNo is not an IFS Inventory Part for this Site.',1;
 BEGIN TRAN;
 IF @RuleId IS NULL
 BEGIN
  IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND RuleCode=@RuleCode)
   THROW 55467,N'RuleCode already exists for Site.',1;
  INSERT MES.FVN_LotCodeRule(SiteCode,LotType,PartNo,RuleCode,RuleName,CreatedBy)
  VALUES(@SiteCode,@LotType,@PartNo,@RuleCode,@RuleName,@Actor);
  SET @RuleId=SCOPE_IDENTITY();
 END
 ELSE
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WITH(UPDLOCK,HOLDLOCK) WHERE RuleId=@RuleId AND SiteCode=@SiteCode AND IsEnabled=1)
   THROW 55468,N'Rule not found/disabled.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion WHERE RuleId=@RuleId AND RuleStatus='PUBLISHED')
     AND EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WHERE RuleId=@RuleId
                AND (LotType<>@LotType OR ISNULL(PartNo,N'')<>ISNULL(@PartNo,N'')))
   THROW 55487,N'Published rule scope (Site + LotType + PartNo) is immutable. Create a new rule for another scope.',1;
  UPDATE MES.FVN_LotCodeRule SET LotType=@LotType,PartNo=@PartNo,RuleCode=@RuleCode,RuleName=@RuleName,
   ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleId=@RuleId;
 END;
 IF @RuleVersionId IS NOT NULL
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion WITH(UPDLOCK,HOLDLOCK)
    WHERE RuleVersionId=@RuleVersionId AND RuleId=@RuleId AND RuleStatus='DRAFT')
   THROW 55469,N'Only DRAFT version can be edited; create a new version for published rules.',1;
  UPDATE MES.FVN_LotCodeRuleVersion SET FormatTemplate=@FormatTemplate,DateFormat=@DateFormat,
   SequenceWidth=@SequenceWidth,SequenceReset=@SequenceReset,EffectiveFrom=ISNULL(@EffectiveFrom,CONVERT(date,GETDATE())),
   ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 END
 ELSE
 BEGIN
  DECLARE @V int=(SELECT ISNULL(MAX(VersionNo),0)+1 FROM MES.FVN_LotCodeRuleVersion WITH(UPDLOCK,HOLDLOCK) WHERE RuleId=@RuleId);
  INSERT MES.FVN_LotCodeRuleVersion(RuleId,VersionNo,FormatTemplate,DateFormat,SequenceWidth,SequenceReset,EffectiveFrom,CreatedBy)
  VALUES(@RuleId,@V,@FormatTemplate,@DateFormat,@SequenceWidth,@SequenceReset,ISNULL(@EffectiveFrom,CONVERT(date,GETDATE())),@Actor);
  SET @RuleVersionId=SCOPE_IDENTITY();
 END;
 COMMIT;
 SELECT @RuleId RuleId,@RuleVersionId RuleVersionId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_Preview',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_Preview;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_Preview
 @RuleVersionId bigint,@RequestDate date,@ShiftCode nvarchar(20)=NULL,@MachineCode nvarchar(40)=NULL,
 @LotPurposeCode varchar(3)='1',@SequenceNo bigint=1
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @T nvarchar(300),@F varchar(12),@W tinyint,@C nvarchar(300),@MachineNo nvarchar(40);
 SELECT @T=FormatTemplate,@F=DateFormat,@W=SequenceWidth FROM MES.FVN_LotCodeRuleVersion
 WHERE RuleVersionId=@RuleVersionId AND RuleStatus IN('DRAFT','PUBLISHED');
 IF @T IS NULL OR @RequestDate IS NULL OR @SequenceNo<1 THROW 55470,N'Rule version/date/sequence invalid.',1;
 IF @SequenceNo>=POWER(CONVERT(bigint,10),@W) THROW 55471,N'Sequence exceeds configured width.',1;
 SET @C=REPLACE(@T,N'{Date}',FORMAT(@RequestDate,@F,'en-US'));
 IF NULLIF(LTRIM(RTRIM(@ShiftCode)),N'') IS NULL
 BEGIN
  SET @C=REPLACE(@C,N'[{Shift}].',N'');
  SET @C=REPLACE(@C,N'.[{Shift}]',N'');
  SET @C=REPLACE(@C,N'[{Shift}]',N'');
 END
 ELSE
 BEGIN
  SET @C=REPLACE(@C,N'[{Shift}].',@ShiftCode+N'.');
  SET @C=REPLACE(@C,N'.[{Shift}]',N'.'+@ShiftCode);
  SET @C=REPLACE(@C,N'[{Shift}]',@ShiftCode);
 END;
 SET @C=REPLACE(@C,N'{Shift}',ISNULL(@ShiftCode,N''));
 SET @C=REPLACE(@C,N'{LotSeq}',RIGHT(REPLICATE('0',@W)+CONVERT(varchar(20),@SequenceNo),@W));
 SET @MachineNo=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');
 IF TRY_CONVERT(bigint,@MachineNo) IS NOT NULL
  SET @MachineNo=CONVERT(nvarchar(40),TRY_CONVERT(bigint,@MachineNo));
 SET @C=REPLACE(@C,N'{MachineNo}',ISNULL(@MachineNo,N''));
 SET @C=REPLACE(@C,N'{Machine}',ISNULL(@MachineCode,N''));
 SET @C=REPLACE(@C,N'{LotPurpose}',ISNULL(@LotPurposeCode,''));
 SET @C=REPLACE(@C,N'{PartNo}',N'PART'); SET @C=REPLACE(@C,N'{Site}',N'SITE');
 IF @C LIKE N'%{%' OR @C LIKE N'%}%' THROW 55472,N'Unsupported/unresolved template token.',1;
 SELECT @C PreviewCode,@RuleVersionId RuleVersionId,@RequestDate RequestDate,@SequenceNo SequenceNo;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_Publish',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_Publish;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_Publish @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 BEGIN TRAN;
 DECLARE @R bigint,@T nvarchar(300),@S varchar(12),@Kind varchar(12),@Part nvarchar(100),@Eff date;
 SELECT @R=v.RuleId,@T=v.FormatTemplate,@S=v.RuleStatus,@Kind=r.LotType,@Part=r.PartNo,@Eff=v.EffectiveFrom
 FROM MES.FVN_LotCodeRuleVersion v WITH(UPDLOCK,HOLDLOCK) JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode AND r.IsEnabled=1;
 IF @R IS NULL OR @S<>'DRAFT' OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
  THROW 55473,N'Only enabled draft rule may be published.',1;
 IF @T NOT LIKE N'%{Date}%' OR @T NOT LIKE N'%{LotSeq}%' THROW 55474,N'Template requires {Date} and {LotSeq}.',1;
 DECLARE @Check nvarchar(300)=@T;
 SET @Check=REPLACE(@Check,N'{Date}',N'');
 SET @Check=REPLACE(@Check,N'{Shift}',N'');
 SET @Check=REPLACE(@Check,N'{LotSeq}',N'');
 SET @Check=REPLACE(@Check,N'{Machine}',N'');
 SET @Check=REPLACE(@Check,N'{MachineNo}',N'');
 SET @Check=REPLACE(@Check,N'{LotPurpose}',N'');
 SET @Check=REPLACE(@Check,N'{PartNo}',N'');
 SET @Check=REPLACE(@Check,N'{Site}',N'');
 IF @Check LIKE N'%{%' OR @Check LIKE N'%}%' THROW 55475,N'Unsupported token in template.',1;
 IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
  WHERE v.RuleStatus='PUBLISHED' AND r.IsEnabled=1 AND r.SiteCode=@SiteCode AND r.LotType=@Kind
   AND ISNULL(r.PartNo,N'')=ISNULL(@Part,N'') AND r.RuleId<>@R AND v.EffectiveFrom<=@Eff)
  THROW 55476,N'Another published rule already covers this Site + LotType + Part scope.',1;
 /* Keep prior published versions for historical and future-effective resolution. The resolver selects the latest effective version. */
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='PUBLISHED',PublishedAtUtc=SYSUTCDATETIME(),PublishedBy=@Actor,
  ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 COMMIT;
 SELECT @RuleVersionId RuleVersionId,'PUBLISHED' RuleStatus;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_Retire',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_Retire;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_Retire @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @RuleId bigint;
 SELECT @RuleId=v.RuleId FROM MES.FVN_LotCodeRuleVersion v
 JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode AND r.IsEnabled=1;
 IF @RuleId IS NULL THROW 55477,N'Rule version not found or rule already disabled.',1;
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='RETIRED',ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME()
 WHERE RuleId=@RuleId AND RuleStatus IN('DRAFT','PUBLISHED');
 UPDATE MES.FVN_LotCodeRule SET IsEnabled=0,ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleId=@RuleId;
 SELECT @RuleVersionId RuleVersionId,'RETIRED' RuleStatus;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCode_Register',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCode_Register;
GO
CREATE PROCEDURE MES.usp_FVN_LotCode_Register
 @MaterialLotId bigint,@RequestDate date=NULL,@ShiftCode nvarchar(20)=NULL,@MachineCode nvarchar(40)=NULL,
 @LotPurposeCode varchar(3)='1',@Actor nvarchar(100),@RequireRule bit=0,@ReturnResult bit=1,@ProductionLotCode nvarchar(120)=NULL OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ShiftCode=NULLIF(LTRIM(RTRIM(@ShiftCode)),N'');
 SET @MachineCode=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');
 SET @LotPurposeCode=NULLIF(LTRIM(RTRIM(@LotPurposeCode)),'');
 SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @LotPurposeCode IS NULL SET @LotPurposeCode='1';
 IF @MaterialLotId IS NULL OR @Actor IS NULL THROW 55478,N'MaterialLotId and Actor required.',1;
 BEGIN TRAN;
 IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId)
 BEGIN
  IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId
            AND ISNULL(LotPurposeCode,'')<>ISNULL(@LotPurposeCode,''))
   THROW 55492,N'LOT already has a registered code with a different 1/2/3 purpose. Existing code is immutable; do not silently overwrite it.',1;
  SELECT @ProductionLotCode=ProductionLotCode FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
  COMMIT;
  IF @ReturnResult=1 SELECT MaterialLotId,@ProductionLotCode ProductionLotCode,RuleVersionId,SequenceNo
   FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
  RETURN;
 END;
 DECLARE @Site nvarchar(30),@Part nvarchar(100),@Lot nvarchar(120),@Kind varchar(12),@Date date,
 @Rule bigint,@Version bigint,@T nvarchar(300),@F varchar(12),@W tinyint,@Reset varchar(24),
 @SeqDate date,@Scope nvarchar(300),@Seq bigint,@Code nvarchar(300),@MachineNo nvarchar(40);
 SELECT @Site=SiteCode,@Part=PartNo,@Lot=LotNo,@Kind=LotType,@Date=ISNULL(@RequestDate,ManufacturedDate)
 FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
 IF @Site IS NULL THROW 55479,N'MaterialLotId not found.',1;
 SET @Date=ISNULL(@Date,CONVERT(date,GETDATE()));
 SELECT TOP(1) @Rule=r.RuleId,@Version=v.RuleVersionId,@T=v.FormatTemplate,@F=v.DateFormat,@W=v.SequenceWidth,@Reset=v.SequenceReset
 FROM MES.FVN_LotCodeRule r JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId
 WHERE r.SiteCode=@Site AND r.LotType=@Kind AND r.IsEnabled=1 AND (r.PartNo=@Part OR r.PartNo IS NULL)
 AND v.RuleStatus='PUBLISHED' AND v.EffectiveFrom<=@Date
 ORDER BY CASE WHEN r.PartNo=@Part THEN 0 ELSE 1 END,v.EffectiveFrom DESC,v.VersionNo DESC;
 IF @Version IS NULL
 BEGIN
  IF @RequireRule=1 THROW 55480,N'No published rule applies to Site + Part + LotType.',1;
  COMMIT; SET @ProductionLotCode=NULL; RETURN;
 END;
 SET @SeqDate=CASE WHEN @Reset LIKE 'DAILY%' THEN @Date ELSE CONVERT(date,'19000101') END;
 SET @Scope=@Site;
 IF @Reset IN('DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE') SET @Scope+=N'|P:'+@Part;
 IF @Reset IN('DAILY_SHIFT','DAILY_PART_SHIFT') SET @Scope+=N'|S:'+ISNULL(@ShiftCode,N'');
 IF @Reset IN('DAILY_MACHINE','DAILY_PART_MACHINE') SET @Scope+=N'|M:'+ISNULL(@MachineCode,N'');
 IF @Reset='GLOBAL' SET @Scope=N'GLOBAL';
 SELECT @Seq=LastValue+1 FROM MES.FVN_LotCodeSequence WITH(UPDLOCK,HOLDLOCK)
 WHERE RuleVersionId=@Version AND SequenceDate=@SeqDate AND ScopeKey=@Scope;
 IF @Seq IS NULL BEGIN SET @Seq=1; INSERT MES.FVN_LotCodeSequence(RuleVersionId,SequenceDate,ScopeKey,LastValue)
  VALUES(@Version,@SeqDate,@Scope,@Seq); END
 ELSE UPDATE MES.FVN_LotCodeSequence SET LastValue=@Seq,ModifiedAtUtc=SYSUTCDATETIME()
  WHERE RuleVersionId=@Version AND SequenceDate=@SeqDate AND ScopeKey=@Scope;
 IF @Seq>=POWER(CONVERT(bigint,10),@W) THROW 55481,N'Sequence capacity reached; publish a wider rule version.',1;
 SET @Code=REPLACE(@T,N'{Date}',FORMAT(@Date,@F,'en-US'));
 IF NULLIF(LTRIM(RTRIM(@ShiftCode)),N'') IS NULL
 BEGIN
  SET @Code=REPLACE(@Code,N'[{Shift}].',N'');
  SET @Code=REPLACE(@Code,N'.[{Shift}]',N'');
  SET @Code=REPLACE(@Code,N'[{Shift}]',N'');
 END
 ELSE
 BEGIN
  SET @Code=REPLACE(@Code,N'[{Shift}].',@ShiftCode+N'.');
  SET @Code=REPLACE(@Code,N'.[{Shift}]',N'.'+@ShiftCode);
  SET @Code=REPLACE(@Code,N'[{Shift}]',@ShiftCode);
 END;
 SET @Code=REPLACE(@Code,N'{Shift}',ISNULL(@ShiftCode,N''));
 SET @Code=REPLACE(@Code,N'{LotSeq}',RIGHT(REPLICATE('0',@W)+CONVERT(varchar(20),@Seq),@W));
 SET @MachineNo=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');
 IF TRY_CONVERT(bigint,@MachineNo) IS NOT NULL
  SET @MachineNo=CONVERT(nvarchar(40),TRY_CONVERT(bigint,@MachineNo));
SET @Code=REPLACE(@Code,N'{MachineNo}',ISNULL(@MachineNo,N''));
 SET @Code=REPLACE(@Code,N'{Machine}',ISNULL(@MachineCode,N''));
 SET @Code=REPLACE(@Code,N'{LotPurpose}',ISNULL(@LotPurposeCode,''));
 SET @Code=REPLACE(@Code,N'{PartNo}',@Part); SET @Code=REPLACE(@Code,N'{Site}',@Site);
 IF (@T LIKE N'%{Machine}%' OR @T LIKE N'%{MachineNo}%') AND NULLIF(LTRIM(RTRIM(@MachineCode)),N'') IS NULL
  THROW 55482,N'The published LOT rule requires a MachineCode, but no active machine mapping was resolved.',1;
 IF @Code LIKE N'%{%' OR @Code LIKE N'%}%' OR LEN(@Code)>120 THROW 55483,N'Generated LOT code invalid/unresolved/too long.',1;
 INSERT MES.FVN_LotCodeRegistration(SiteCode,PartNo,MaterialLotId,InternalLotNo,LotType,RuleId,RuleVersionId,
  ProductionLotCode,RequestDate,ShiftCode,MachineCode,LotPurposeCode,SequenceNo,RegisteredBy)
 VALUES(@Site,@Part,@MaterialLotId,@Lot,@Kind,@Rule,@Version,@Code,@Date,@ShiftCode,@MachineCode,@LotPurposeCode,@Seq,@Actor);
 SET @ProductionLotCode=@Code;
 COMMIT;
 SELECT @MaterialLotId MaterialLotId,@ProductionLotCode ProductionLotCode,@Version RuleVersionId,@Seq SequenceNo;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotCodeRegistrationAdmin',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotCodeRegistrationAdmin;
GO
CREATE VIEW MES.vw_FVN_LotCodeRegistrationAdmin AS
SELECT g.SiteCode,g.PartNo,g.MaterialLotId,g.InternalLotNo,g.LotType,g.ProductionLotCode,
       g.RequestDate,g.ShiftCode,g.MachineCode,g.LotPurposeCode,g.SequenceNo,
       g.RuleId,r.RuleCode,g.RuleVersionId,v.VersionNo,g.RegisteredBy,g.RegisteredAtUtc
FROM MES.FVN_LotCodeRegistration g
JOIN MES.FVN_LotCodeRule r ON r.RuleId=g.RuleId
JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleVersionId=g.RuleVersionId;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCode_Resolve',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCode_Resolve;
GO
CREATE PROCEDURE MES.usp_FVN_LotCode_Resolve
    @SiteCode nvarchar(30),@ProductionLotCode nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @ProductionLotCode=NULLIF(LTRIM(RTRIM(@ProductionLotCode)),N'');
    IF @SiteCode=N'' OR @ProductionLotCode IS NULL
        THROW 55490,N'SiteCode and ProductionLotCode are required.',1;
    SELECT g.MaterialLotId,g.SiteCode,g.PartNo,g.InternalLotNo,g.LotType,g.ProductionLotCode,
           g.RuleVersionId,v.VersionNo,g.RequestDate,g.SequenceNo
    FROM MES.FVN_LotCodeRegistration g
    JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleVersionId=g.RuleVersionId
    WHERE g.SiteCode=@SiteCode AND g.ProductionLotCode=@ProductionLotCode;
    IF @@ROWCOUNT=0 THROW 55491,N'ProductionLotCode is not registered in this Site.',1;
END;
GO

/* Automatically issue business LOT code when a production LOT is born. Rollout is backward compatible:
   without a published rule, production still creates the existing 20-character internal LotNo. */
IF OBJECT_ID(N'MES.tr_FVN_ProductionLot_RegisterBusinessLotCode',N'TR') IS NOT NULL
 DROP TRIGGER MES.tr_FVN_ProductionLot_RegisterBusinessLotCode;
GO
CREATE TRIGGER MES.tr_FVN_ProductionLot_RegisterBusinessLotCode ON MES.FVN_ProductionLot
AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Id bigint,@Site nvarchar(30),@Shift nvarchar(20),@ResolvedShift nvarchar(20),@Line varchar(3),@Dept varchar(4),
 @Machine nvarchar(40),@Date date,@Purpose varchar(3),@Actor nvarchar(100),@Code nvarchar(120);
 DECLARE c CURSOR LOCAL FAST_FORWARD FOR
 SELECT i.MaterialLotId,i.SiteCode,o.ShiftCode,o.LotLineCode,o.DepartmentCode,o.ProductionDate,
        i.LotPurposeCode,ISNULL(i.CreatedBy,N'MES')
 FROM inserted i JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=i.ProductionOrderId;
 OPEN c; FETCH NEXT FROM c INTO @Id,@Site,@Shift,@Line,@Dept,@Date,@Purpose,@Actor;
 WHILE @@FETCH_STATUS=0
 BEGIN
  SELECT @Machine=MachineCode4 FROM MES.FVN_ProductionLotMachineCodeMap
   WHERE SiteCode=@Site AND LotLineCode=@Line AND DepartmentCode=@Dept AND IsActive=1;
  SET @ResolvedShift=CASE WHEN LEFT(@Shift,1)='0' THEN NULL ELSE LEFT(@Shift,1) END;
  EXEC MES.usp_FVN_LotCode_Register @MaterialLotId=@Id,@RequestDate=@Date,@ShiftCode=@ResolvedShift,
   @MachineCode=@Machine,@LotPurposeCode=@Purpose,@Actor=@Actor,@RequireRule=0,@ReturnResult=0,@ProductionLotCode=@Code OUTPUT;
  SET @Machine=NULL; SET @Code=NULL;
  FETCH NEXT FROM c INTO @Id,@Site,@Shift,@Line,@Dept,@Date,@Purpose,@Actor;
 END;
 CLOSE c; DEALLOCATE c;
END;
GO
/* Extend the established production LOT creation contract with the 1/2/3 purpose and return both identifiers.
   Existing callers remain compatible because the new parameter is optional and appended. */
GO
ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create
 @ProductionOrderId bigint,@ProducedAtUtc datetime2(3),@GoodQty decimal(19,6),
 @NgQty decimal(19,6),@IsFinishedProduct bit,@CreatedBy nvarchar(100),@LotPurposeCode varchar(3)='1'
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @LotPurposeCode=ISNULL(NULLIF(LTRIM(RTRIM(@LotPurposeCode)),''),'1');
 IF @GoodQty<=0 OR @NgQty<0 THROW 53420,N'GoodQty must be positive and NgQty cannot be negative.',1;
 IF @LotPurposeCode NOT IN('1','2','3') THROW 55493,N'LotPurposeCode must be 1 (normal), 2 (repair), or 3 (special).',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Site nvarchar(30),@Part nvarchar(100),@Shift nvarchar(20),@PlanLine nvarchar(30),
   @Dept nvarchar(4),@ProdDate date,@PlannedQty decimal(19,6),@LotLine varchar(3),@LotDept varchar(4),
   @Lot char(20),@ItemId5 char(5),@MaterialLotId bigint,@ProductionLotId bigint,@Status varchar(20),
   @MachineCode nvarchar(40),@ResolvedShift nvarchar(20),@ExpectedOutputLotType varchar(12),@ProductionLotCode nvarchar(120);
  SELECT @Site=SiteCode,@Part=ProductPartNo,@Shift=ShiftCode,@PlanLine=ProductionLineCode,
   @Dept=DepartmentCode,@ProdDate=ProductionDate,@PlannedQty=PlannedQty,@Status=Status,
   @LotLine=LotLineCode,@LotDept=DepartmentCode
  FROM MES.FVN_ProductionOrder WITH(UPDLOCK,HOLDLOCK) WHERE ProductionOrderId=@ProductionOrderId;
  IF @Site IS NULL THROW 53421,N'Production order not found.',1;
  IF @Status NOT IN('RELEASED','RUNNING') THROW 53422,N'Only released/running order can create production LOT.',1;
  IF @GoodQty+@NgQty>@PlannedQty THROW 53426,N'Production output quantity exceeds the order planned quantity.',1;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part
   SET @ExpectedOutputLotType=CASE WHEN @IsFinishedProduct=1 THEN 'FG' ELSE 'WIP' END;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part
    AND IsActive=1 AND OutputLotType=@ExpectedOutputLotType)
    THROW 53425,N'IsFinishedProduct does not match the configured WIP/FG policy for this part.',1;
  EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@ProdDate,@SiteCode=@Site,@PartNo=@Part,
   @ShiftCode=@Shift,@LineCode=@LotLine,@DepartmentCode=@LotDept,@LotNo=@Lot OUTPUT,@ItemId5=@ItemId5 OUTPUT;
  SELECT @MaterialLotId=MaterialLotId FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@Site AND PartNo=@Part AND LotNo=@Lot;
  IF @MaterialLotId IS NULL
  BEGIN
   INSERT MES.FVN_MaterialLot(SiteCode,PartNo,LotNo,LotType,ManufacturedDate,LotStatus,SourceSystem,SourceReference)
   VALUES(@Site,@Part,@Lot,CASE WHEN @IsFinishedProduct=1 THEN 'FG' ELSE 'WIP' END,
    @ProdDate,'AVAILABLE','MES',N'PRODUCTION_ORDER:'+CONVERT(nvarchar(30),@ProductionOrderId));
   SET @MaterialLotId=SCOPE_IDENTITY();
  END
  ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId
   AND LotType=CASE WHEN @IsFinishedProduct=1 THEN 'FG' ELSE 'WIP' END)
   THROW 53423,N'Existing canonical LOT has a conflicting LOT type.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLot WHERE MaterialLotId=@MaterialLotId)
  BEGIN
   SELECT @ProductionLotId=ProductionLotId FROM MES.FVN_ProductionLot WHERE MaterialLotId=@MaterialLotId;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLot WHERE ProductionLotId=@ProductionLotId
    AND ProductionOrderId=@ProductionOrderId AND GoodQty=@GoodQty AND NgQty=@NgQty
    AND LotPurposeCode=@LotPurposeCode)
    THROW 53424,N'Production LOT already exists with different order, quantities, or purpose code.',1;
  END
  ELSE
  BEGIN
   INSERT MES.FVN_ProductionLot(SiteCode,ProductionOrderId,MaterialLotId,IsFinishedProduct,GoodQty,NgQty,ProducedAtUtc,CreatedBy,LotPurposeCode)
   VALUES(@Site,@ProductionOrderId,@MaterialLotId,@IsFinishedProduct,@GoodQty,@NgQty,@ProducedAtUtc,@CreatedBy,@LotPurposeCode);
   SET @ProductionLotId=SCOPE_IDENTITY();
  END;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLotTraceIndex WHERE ProductionLotId=@ProductionLotId)
   INSERT MES.FVN_ProductionLotTraceIndex(ProductionLotId,ProductionOrderId,MaterialLotId)
   VALUES(@ProductionLotId,@ProductionOrderId,@MaterialLotId);
  SELECT @MachineCode=MachineCode4 FROM MES.FVN_ProductionLotMachineCodeMap
   WHERE SiteCode=@Site AND LotLineCode=@LotLine AND DepartmentCode=@LotDept AND IsActive=1;
  SET @ResolvedShift=CASE WHEN LEFT(@Shift,1)='0' THEN NULL ELSE LEFT(@Shift,1) END;
  EXEC MES.usp_FVN_LotCode_Register @MaterialLotId=@MaterialLotId,@RequestDate=@ProdDate,@ShiftCode=@ResolvedShift,
   @MachineCode=@MachineCode,@LotPurposeCode=@LotPurposeCode,@Actor=@CreatedBy,@RequireRule=0,
   @ReturnResult=0,@ProductionLotCode=@ProductionLotCode OUTPUT;
  UPDATE MES.FVN_ProductionOrder SET Status='RUNNING' WHERE ProductionOrderId=@ProductionOrderId;
  COMMIT;
  SELECT @ProductionLotCode=ProductionLotCode FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
  SELECT @ProductionLotId ProductionLotId,@MaterialLotId MaterialLotId,@Lot LotNo,
   @ProductionLotCode ProductionLotCode,@GoodQty GoodQty,@NgQty NgQty,@LotPurposeCode LotPurposeCode;
 END TRY
 BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='154')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('154',N'Versioned LOT code rules and business LOT code issuance');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='154';
GO
