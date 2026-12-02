/* Migration 158: LOT code rule lifecycle hardening (follow-up to 154).
   - DRAFT -> VALIDATED -> PUBLISHED -> RETIRED (explicit validation step and procedure).
   - Retire acts on ONE version only; the rule and its other versions stay usable and visible.
   - Single renderer for Preview and Register; optional segments never leave stray separators.
   - Publish/Validate reject back-dated EffectiveFrom that would re-issue dates already issued.
   - Legacy 20-character rule is recorded as retired V1 per Site; existing production LOTs are backfilled.
   - LOT code registrations become immutable (no UPDATE / DELETE).
   Apply after 154 (and 155 if present). SQL Server 2016+. Safe to re-run. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55570,N'Migration 158 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='154')
 THROW 55571,N'Apply migration 154 first.',1;
IF OBJECT_ID(N'MES.FVN_LotCodeRuleVersion',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_LotCodeRegistration',N'U') IS NULL
 THROW 55572,N'LOT code rule tables from migration 154 are required.',1;
GO
/* ---------- 1. Columns and status constraint ---------- */
IF COL_LENGTH(N'MES.FVN_LotCodeRuleVersion',N'ValidatedAtUtc') IS NULL ALTER TABLE MES.FVN_LotCodeRuleVersion ADD ValidatedAtUtc datetime2(3) NULL;
IF COL_LENGTH(N'MES.FVN_LotCodeRuleVersion',N'ValidatedBy') IS NULL ALTER TABLE MES.FVN_LotCodeRuleVersion ADD ValidatedBy nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_LotCodeRuleVersion',N'RetiredAtUtc') IS NULL ALTER TABLE MES.FVN_LotCodeRuleVersion ADD RetiredAtUtc datetime2(3) NULL;
IF COL_LENGTH(N'MES.FVN_LotCodeRuleVersion',N'RetiredBy') IS NULL ALTER TABLE MES.FVN_LotCodeRuleVersion ADD RetiredBy nvarchar(100) NULL;
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_LotRuleVersion_Status' AND parent_object_id=OBJECT_ID(N'MES.FVN_LotCodeRuleVersion'))
 ALTER TABLE MES.FVN_LotCodeRuleVersion DROP CONSTRAINT CK_FVN_LotRuleVersion_Status;
ALTER TABLE MES.FVN_LotCodeRuleVersion WITH CHECK ADD CONSTRAINT CK_FVN_LotRuleVersion_Status
 CHECK(RuleStatus IN('DRAFT','VALIDATED','PUBLISHED','RETIRED'));
GO
/* ---------- 2. Shared rendering ---------- */
IF OBJECT_ID(N'MES.fn_FVN_LotCode_Normalize',N'FN') IS NOT NULL DROP FUNCTION MES.fn_FVN_LotCode_Normalize;
GO
/* Collapses doubled separators and trims leading/trailing separators produced by empty optional segments. */
CREATE FUNCTION MES.fn_FVN_LotCode_Normalize(@Code nvarchar(300)) RETURNS nvarchar(300)
AS
BEGIN
 DECLARE @C nvarchar(300)=LTRIM(RTRIM(ISNULL(@Code,N'')));
 WHILE CHARINDEX(N'..',@C)>0 SET @C=REPLACE(@C,N'..',N'.');
 WHILE CHARINDEX(N'--',@C)>0 SET @C=REPLACE(@C,N'--',N'-');
 WHILE CHARINDEX(N'__',@C)>0 SET @C=REPLACE(@C,N'__',N'_');
 WHILE LEN(@C)>0 AND LEFT(@C,1) IN(N'.',N'-',N'_') SET @C=STUFF(@C,1,1,N'');
 WHILE LEN(@C)>0 AND RIGHT(@C,1) IN(N'.',N'-',N'_') SET @C=LEFT(@C,LEN(@C)-1);
 RETURN @C;
END;
GO
IF OBJECT_ID(N'MES.fn_FVN_LotCode_Render',N'FN') IS NOT NULL DROP FUNCTION MES.fn_FVN_LotCode_Render;
GO
CREATE FUNCTION MES.fn_FVN_LotCode_Render(
 @Template nvarchar(300),@DateFormat varchar(12),@SeqWidth tinyint,@RequestDate date,@ShiftCode nvarchar(20),
 @SequenceNo bigint,@MachineCode nvarchar(40),@LotPurposeCode varchar(3),@PartNo nvarchar(100),@SiteCode nvarchar(30))
RETURNS nvarchar(300)
AS
BEGIN
 DECLARE @C nvarchar(300)=REPLACE(@Template,N'{Date}',FORMAT(@RequestDate,@DateFormat,'en-US'));
 DECLARE @Shift nvarchar(20)=NULLIF(LTRIM(RTRIM(@ShiftCode)),N'');
 DECLARE @MachineNo nvarchar(40)=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');
 IF @Shift IS NULL
 BEGIN
  SET @C=REPLACE(@C,N'[{Shift}].',N'');
  SET @C=REPLACE(@C,N'.[{Shift}]',N'');
  SET @C=REPLACE(@C,N'[{Shift}]',N'');
 END
 ELSE
 BEGIN
  SET @C=REPLACE(@C,N'[{Shift}].',@Shift+N'.');
  SET @C=REPLACE(@C,N'.[{Shift}]',N'.'+@Shift);
  SET @C=REPLACE(@C,N'[{Shift}]',@Shift);
 END;
 SET @C=REPLACE(@C,N'{Shift}',ISNULL(@Shift,N''));
 SET @C=REPLACE(@C,N'{LotSeq}',RIGHT(REPLICATE('0',@SeqWidth)+CONVERT(varchar(20),@SequenceNo),@SeqWidth));
 IF TRY_CONVERT(bigint,@MachineNo) IS NOT NULL SET @MachineNo=CONVERT(nvarchar(40),TRY_CONVERT(bigint,@MachineNo));
 SET @C=REPLACE(@C,N'{MachineNo}',ISNULL(@MachineNo,N''));
 SET @C=REPLACE(@C,N'{Machine}',ISNULL(NULLIF(LTRIM(RTRIM(@MachineCode)),N''),N''));
 SET @C=REPLACE(@C,N'{LotPurpose}',ISNULL(@LotPurposeCode,''));
 SET @C=REPLACE(@C,N'{PartNo}',ISNULL(@PartNo,N''));
 SET @C=REPLACE(@C,N'{Site}',ISNULL(@SiteCode,N''));
 RETURN MES.fn_FVN_LotCode_Normalize(@C);
END;
GO
/* ---------- 3. Legacy 20-character rule as retired V1 + backfill ---------- */
INSERT MES.FVN_LotCodeRule(SiteCode,LotType,PartNo,RuleCode,RuleName,IsEnabled,CreatedBy)
SELECT s.SiteCode,t.LotType,NULL,N'LEGACY20-'+t.LotType,N'Legacy 20-character production LOT ('+t.LotType+N')',0,N'MIGRATION-158'
FROM dbo.FVN_PCTPSite s CROSS JOIN (VALUES('WIP'),('FG')) t(LotType)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule r WHERE r.SiteCode=s.SiteCode AND r.RuleCode=N'LEGACY20-'+t.LotType);
GO
INSERT MES.FVN_LotCodeRuleVersion(RuleId,VersionNo,RuleStatus,FormatTemplate,DateFormat,SequenceWidth,SequenceReset,EffectiveFrom,CreatedBy,RetiredAtUtc,RetiredBy)
SELECT r.RuleId,1,'RETIRED',N'{LegacyLotNo}','ddMMyy',1,'GLOBAL',CONVERT(date,'19000101'),N'MIGRATION-158',SYSUTCDATETIME(),N'MIGRATION-158'
FROM MES.FVN_LotCodeRule r
WHERE r.RuleCode LIKE N'LEGACY20-%' AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v WHERE v.RuleId=r.RuleId);
GO
/* Backfill: existing production LOTs without a registration get the legacy version (code = internal LotNo).
   Skipped when the same code already exists in the Site (UQ_FVN_LotCodeReg_Code) - reported below. */
;WITH Cand AS(
 SELECT ml.SiteCode,ml.PartNo,ml.MaterialLotId,ml.LotNo,ml.LotType,pl.LotPurposeCode,
        RequestDate=ISNULL(ml.ManufacturedDate,CONVERT(date,pl.ProducedAtUtc)),
        Dup=COUNT(*) OVER(PARTITION BY ml.SiteCode,ml.LotNo)
 FROM MES.FVN_ProductionLot pl JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
 WHERE ml.LotType IN('WIP','FG')
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration g WHERE g.MaterialLotId=ml.MaterialLotId))
INSERT MES.FVN_LotCodeRegistration(SiteCode,PartNo,MaterialLotId,InternalLotNo,LotType,RuleId,RuleVersionId,ProductionLotCode,
 RequestDate,ShiftCode,MachineCode,LotPurposeCode,SequenceNo,RegisteredBy)
SELECT c.SiteCode,c.PartNo,c.MaterialLotId,c.LotNo,c.LotType,r.RuleId,v.RuleVersionId,c.LotNo,
 c.RequestDate,NULL,NULL,c.LotPurposeCode,0,N'MIGRATION-158'
FROM Cand c
JOIN MES.FVN_LotCodeRule r ON r.SiteCode=c.SiteCode AND r.RuleCode=N'LEGACY20-'+c.LotType
JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId AND v.VersionNo=1
WHERE c.Dup=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration x WHERE x.SiteCode=c.SiteCode AND x.ProductionLotCode=c.LotNo);
DECLARE @Backfilled int=@@ROWCOUNT;
DECLARE @Skipped int=(SELECT COUNT(*) FROM MES.FVN_ProductionLot pl JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
 WHERE ml.LotType IN('WIP','FG') AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration g WHERE g.MaterialLotId=ml.MaterialLotId));
PRINT CONCAT(N'158 legacy backfill: registered=',@Backfilled,N', production LOTs still without registration=',@Skipped,N' (duplicate LotNo within Site).');
GO
/* ---------- 4. Registrations are immutable ---------- */
IF OBJECT_ID(N'MES.tr_FVN_LotCodeRegistration_Immutable',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_LotCodeRegistration_Immutable;
GO
CREATE TRIGGER MES.tr_FVN_LotCodeRegistration_Immutable ON MES.FVN_LotCodeRegistration
AFTER UPDATE,DELETE AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
 THROW 55573,N'LOT code registrations are immutable. Issue a new LOT instead of changing an issued code.',1;
END;
GO
/* ---------- 5. Admin view (new columns appended) ---------- */
ALTER VIEW MES.vw_FVN_LotCodeRuleAdmin AS
SELECT r.SiteCode,r.RuleId,r.LotType,r.PartNo,r.RuleCode,r.RuleName,r.IsEnabled,
 v.RuleVersionId,v.VersionNo,v.RuleStatus,v.FormatTemplate,v.DateFormat,v.SequenceWidth,
 v.SequenceReset,v.EffectiveFrom,v.PublishedAtUtc,v.PublishedBy,
 v.ValidatedAtUtc,v.ValidatedBy,v.RetiredAtUtc,v.RetiredBy
FROM MES.FVN_LotCodeRule r LEFT JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId WHERE r.IsEnabled=1;
GO
/* ---------- 6. SaveDraft: editing a VALIDATED version sends it back to DRAFT ---------- */
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft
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
 IF @RuleCode LIKE N'LEGACY20-%' THROW 55574,N'RuleCode prefix LEGACY20- is reserved for the legacy V1 rule.',1;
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
  IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion WHERE RuleId=@RuleId AND RuleStatus IN('PUBLISHED','RETIRED'))
     AND EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WHERE RuleId=@RuleId
                AND (LotType<>@LotType OR ISNULL(PartNo,N'')<>ISNULL(@PartNo,N'')))
   THROW 55487,N'Published rule scope (Site + LotType + PartNo) is immutable. Create a new rule for another scope.',1;
  UPDATE MES.FVN_LotCodeRule SET LotType=@LotType,PartNo=@PartNo,RuleCode=@RuleCode,RuleName=@RuleName,
   ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleId=@RuleId;
 END;
 IF @RuleVersionId IS NOT NULL
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion WITH(UPDLOCK,HOLDLOCK)
    WHERE RuleVersionId=@RuleVersionId AND RuleId=@RuleId AND RuleStatus IN('DRAFT','VALIDATED'))
   THROW 55469,N'Only DRAFT or VALIDATED version can be edited; create a new version for published rules.',1;
  UPDATE MES.FVN_LotCodeRuleVersion SET FormatTemplate=@FormatTemplate,DateFormat=@DateFormat,
   SequenceWidth=@SequenceWidth,SequenceReset=@SequenceReset,EffectiveFrom=ISNULL(@EffectiveFrom,CONVERT(date,GETDATE())),
   RuleStatus='DRAFT',ValidatedAtUtc=NULL,ValidatedBy=NULL,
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
/* ---------- 7. Preview uses the shared renderer ---------- */
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Preview
 @RuleVersionId bigint,@RequestDate date,@ShiftCode nvarchar(20)=NULL,@MachineCode nvarchar(40)=NULL,
 @LotPurposeCode varchar(3)='1',@SequenceNo bigint=1,@PartNo nvarchar(100)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @T nvarchar(300),@F varchar(12),@W tinyint,@Site nvarchar(30),@RulePart nvarchar(100),@C nvarchar(300);
 SELECT @T=v.FormatTemplate,@F=v.DateFormat,@W=v.SequenceWidth,@Site=r.SiteCode,@RulePart=r.PartNo
 FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND v.RuleStatus IN('DRAFT','VALIDATED','PUBLISHED');
 IF @T IS NULL OR @RequestDate IS NULL OR @SequenceNo<1 THROW 55470,N'Rule version/date/sequence invalid.',1;
 IF @SequenceNo>=POWER(CONVERT(bigint,10),@W) THROW 55471,N'Sequence exceeds configured width.',1;
 IF (@T LIKE N'%{Machine}%' OR @T LIKE N'%{MachineNo}%') AND NULLIF(LTRIM(RTRIM(@MachineCode)),N'') IS NULL
  THROW 55584,N'This rule uses the machine segment; enter a MachineCode to preview it.',1;
 SET @C=MES.fn_FVN_LotCode_Render(@T,@F,@W,@RequestDate,@ShiftCode,@SequenceNo,@MachineCode,@LotPurposeCode,
  ISNULL(@RulePart,ISNULL(NULLIF(LTRIM(RTRIM(@PartNo)),N''),N'PART')),@Site);
 IF @C LIKE N'%{%' OR @C LIKE N'%}%' THROW 55472,N'Unsupported/unresolved template token.',1;
 SELECT @C PreviewCode,@RuleVersionId RuleVersionId,@RequestDate RequestDate,@SequenceNo SequenceNo;
END;
GO
/* ---------- 8. Validation core + Validate + Publish + Retire ---------- */
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_ValidateCore',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_ValidateCore;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_ValidateCore
 @SiteCode nvarchar(30),@RuleVersionId bigint,@SampleCode nvarchar(300) OUTPUT,@MaxLength int OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @R bigint,@T nvarchar(300),@F varchar(12),@W tinyint,@Reset varchar(24),@Eff date,@S varchar(12),
  @Kind varchar(12),@Part nvarchar(100);
 SELECT @R=v.RuleId,@T=v.FormatTemplate,@F=v.DateFormat,@W=v.SequenceWidth,@Reset=v.SequenceReset,@Eff=v.EffectiveFrom,
  @S=v.RuleStatus,@Kind=r.LotType,@Part=r.PartNo
 FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode AND r.IsEnabled=1;
 IF @R IS NULL THROW 55575,N'Rule version not found for Site (or rule disabled).',1;
 IF @S NOT IN('DRAFT','VALIDATED') THROW 55576,N'Only DRAFT or VALIDATED versions can be validated.',1;
 IF @T NOT LIKE N'%{Date}%' OR @T NOT LIKE N'%{LotSeq}%' THROW 55474,N'Template requires {Date} and {LotSeq}.',1;
 DECLARE @Check nvarchar(300)=@T;
 SET @Check=REPLACE(@Check,N'[{Shift}]',N'{Shift}');
 SET @Check=REPLACE(@Check,N'{Date}',N''); SET @Check=REPLACE(@Check,N'{Shift}',N'');
 SET @Check=REPLACE(@Check,N'{LotSeq}',N''); SET @Check=REPLACE(@Check,N'{MachineNo}',N'');
 SET @Check=REPLACE(@Check,N'{Machine}',N''); SET @Check=REPLACE(@Check,N'{LotPurpose}',N'');
 SET @Check=REPLACE(@Check,N'{PartNo}',N''); SET @Check=REPLACE(@Check,N'{Site}',N'');
 IF @Check LIKE N'%{%' OR @Check LIKE N'%}%' THROW 55475,N'Unsupported token in template.',1;
 /* Counter scope must be visible in the code, otherwise two scopes issue the same text. */
 IF @Reset IN('DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE') AND @Part IS NULL AND @T NOT LIKE N'%{PartNo}%'
  THROW 55577,N'Sequence resets per PartNo but the template has no {PartNo}; codes of different parts would collide.',1;
 IF @Reset IN('DAILY_SHIFT','DAILY_PART_SHIFT') AND @T NOT LIKE N'%{Shift}%'
  THROW 55578,N'Sequence resets per shift but the template has no {Shift}; codes of different shifts would collide.',1;
 IF @Reset IN('DAILY_MACHINE','DAILY_PART_MACHINE') AND @T NOT LIKE N'%{Machine}%' AND @T NOT LIKE N'%{MachineNo}%'
  THROW 55579,N'Sequence resets per machine but the template has no machine segment; codes of different machines would collide.',1;
 DECLARE @MachineLen int=0;
 IF @T LIKE N'%{Machine}%' OR @T LIKE N'%{MachineNo}%'
 BEGIN
  SELECT @MachineLen=ISNULL(MAX(LEN(MachineCode4)),0) FROM MES.FVN_ProductionLotMachineCodeMap WHERE SiteCode=@SiteCode AND IsActive=1;
  IF @MachineLen=0 THROW 55580,N'Template uses the machine segment but the Site has no active machine mapping.',1;
 END;
 DECLARE @PartLen int=ISNULL(LEN(@Part),0);
 IF @PartLen=0 AND @T LIKE N'%{PartNo}%'
  SELECT @PartLen=ISNULL(MAX(LEN(PartNo)),0) FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode;
 DECLARE @Sample nvarchar(300)=MES.fn_FVN_LotCode_Render(@T,@F,@W,CONVERT(date,'2099-12-31'),N'9',
  POWER(CONVERT(bigint,10),@W)-1,REPLICATE(N'M',NULLIF(@MachineLen,0)),'3',
  CASE WHEN @Part IS NOT NULL THEN @Part ELSE REPLICATE(N'P',NULLIF(@PartLen,0)) END,@SiteCode);
 IF @Sample LIKE N'%{%' OR @Sample LIKE N'%}%' THROW 55483,N'Generated LOT code invalid/unresolved.',1;
 IF LEN(@Sample)>120 THROW 55581,N'Worst-case LOT code is longer than 120 characters.',1;
 IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration g
           JOIN MES.FVN_LotCodeRule r2 ON r2.RuleId=g.RuleId
           WHERE g.SiteCode=@SiteCode AND g.LotType=@Kind AND (@Part IS NULL OR g.PartNo=@Part)
             AND g.RuleVersionId<>@RuleVersionId AND g.RequestDate>=@Eff AND r2.RuleCode NOT LIKE N'LEGACY20-%')
  THROW 55582,N'EffectiveFrom is on/before the date of LOTs already issued by another rule version. Choose a later effective date.',1;
 SET @SampleCode=@Sample; SET @MaxLength=LEN(@Sample);
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_LotCodeRule_Validate',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LotCodeRule_Validate;
GO
CREATE PROCEDURE MES.usp_FVN_LotCodeRule_Validate @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @Actor IS NULL THROW 55583,N'Actor is required.',1;
 DECLARE @Sample nvarchar(300),@Len int;
 BEGIN TRAN;
 EXEC MES.usp_FVN_LotCodeRule_ValidateCore @SiteCode=@SiteCode,@RuleVersionId=@RuleVersionId,@SampleCode=@Sample OUTPUT,@MaxLength=@Len OUTPUT;
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='VALIDATED',ValidatedAtUtc=SYSUTCDATETIME(),ValidatedBy=@Actor,
  ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 COMMIT;
 SELECT @RuleVersionId RuleVersionId,'VALIDATED' RuleStatus,@Sample WorstCaseSample,@Len MaxCodeLength;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Publish @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 BEGIN TRAN;
 DECLARE @R bigint,@S varchar(12),@Kind varchar(12),@Part nvarchar(100),@Eff date;
 SELECT @R=v.RuleId,@S=v.RuleStatus,@Kind=r.LotType,@Part=r.PartNo,@Eff=v.EffectiveFrom
 FROM MES.FVN_LotCodeRuleVersion v WITH(UPDLOCK,HOLDLOCK) JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode AND r.IsEnabled=1;
 IF @R IS NULL OR @S NOT IN('DRAFT','VALIDATED') OR @Actor IS NULL
  THROW 55473,N'Only enabled draft/validated rule may be published.',1;
 /* Publishing always re-runs validation, so a VALIDATED flag can never be stale. */
 DECLARE @Sample nvarchar(300),@Len int;
 EXEC MES.usp_FVN_LotCodeRule_ValidateCore @SiteCode=@SiteCode,@RuleVersionId=@RuleVersionId,@SampleCode=@Sample OUTPUT,@MaxLength=@Len OUTPUT;
 IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
  WHERE v.RuleStatus='PUBLISHED' AND r.IsEnabled=1 AND r.SiteCode=@SiteCode AND r.LotType=@Kind
   AND ISNULL(r.PartNo,N'')=ISNULL(@Part,N'') AND r.RuleId<>@R AND v.EffectiveFrom<=@Eff)
  THROW 55476,N'Another published rule already covers this Site + LotType + Part scope.',1;
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='PUBLISHED',PublishedAtUtc=SYSUTCDATETIME(),PublishedBy=@Actor,
  ValidatedAtUtc=ISNULL(ValidatedAtUtc,SYSUTCDATETIME()),ValidatedBy=ISNULL(ValidatedBy,@Actor),
  ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 COMMIT;
 SELECT @RuleVersionId RuleVersionId,'PUBLISHED' RuleStatus;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Retire @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 IF @Actor IS NULL THROW 55583,N'Actor is required.',1;
 DECLARE @S varchar(12);
 SELECT @S=v.RuleStatus FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode;
 IF @S IS NULL THROW 55477,N'Rule version not found for Site.',1;
 IF @S='RETIRED' THROW 55585,N'Version is already retired.',1;
 /* Only the selected version is retired. Other versions and the rule stay usable; issued codes stay readable. */
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='RETIRED',RetiredAtUtc=SYSUTCDATETIME(),RetiredBy=@Actor,
  ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 SELECT @RuleVersionId RuleVersionId,'RETIRED' RuleStatus;
END;
GO
/* ---------- 9. Register: shared renderer, early machine check, legacy V1 fallback ---------- */
ALTER PROCEDURE MES.usp_FVN_LotCode_Register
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
 @SeqDate date,@Scope nvarchar(300),@Seq bigint,@Code nvarchar(300);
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
  /* No published rule: record the LOT under the legacy V1 (code = internal LotNo) so every LOT keeps a rule version.
     If that code is already taken in the Site, keep the previous behaviour (no registration). */
  SELECT TOP(1) @Rule=r.RuleId,@Version=v.RuleVersionId FROM MES.FVN_LotCodeRule r
  JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId AND v.VersionNo=1
  WHERE r.SiteCode=@Site AND r.RuleCode=N'LEGACY20-'+@Kind;
  IF @Version IS NULL OR EXISTS(SELECT 1 FROM MES.FVN_LotCodeRegistration WHERE SiteCode=@Site AND ProductionLotCode=@Lot)
  BEGIN COMMIT; SET @ProductionLotCode=NULL; RETURN; END;
  INSERT MES.FVN_LotCodeRegistration(SiteCode,PartNo,MaterialLotId,InternalLotNo,LotType,RuleId,RuleVersionId,
   ProductionLotCode,RequestDate,ShiftCode,MachineCode,LotPurposeCode,SequenceNo,RegisteredBy)
  VALUES(@Site,@Part,@MaterialLotId,@Lot,@Kind,@Rule,@Version,@Lot,@Date,@ShiftCode,@MachineCode,@LotPurposeCode,0,@Actor);
  SET @ProductionLotCode=@Lot;
  COMMIT;
  IF @ReturnResult=1 SELECT @MaterialLotId MaterialLotId,@ProductionLotCode ProductionLotCode,@Version RuleVersionId,CONVERT(bigint,0) SequenceNo;
  RETURN;
 END;
 IF (@T LIKE N'%{Machine}%' OR @T LIKE N'%{MachineNo}%') AND @MachineCode IS NULL
  THROW 55482,N'The published LOT rule requires a MachineCode, but no active machine mapping was resolved.',1;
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
 SET @Code=MES.fn_FVN_LotCode_Render(@T,@F,@W,@Date,@ShiftCode,@Seq,@MachineCode,@LotPurposeCode,@Part,@Site);
 IF @Code LIKE N'%{%' OR @Code LIKE N'%}%' OR LEN(@Code)>120 THROW 55483,N'Generated LOT code invalid/unresolved/too long.',1;
 INSERT MES.FVN_LotCodeRegistration(SiteCode,PartNo,MaterialLotId,InternalLotNo,LotType,RuleId,RuleVersionId,
  ProductionLotCode,RequestDate,ShiftCode,MachineCode,LotPurposeCode,SequenceNo,RegisteredBy)
 VALUES(@Site,@Part,@MaterialLotId,@Lot,@Kind,@Rule,@Version,@Code,@Date,@ShiftCode,@MachineCode,@LotPurposeCode,@Seq,@Actor);
 SET @ProductionLotCode=@Code;
 COMMIT;
 IF @ReturnResult=1 SELECT @MaterialLotId MaterialLotId,@ProductionLotCode ProductionLotCode,@Version RuleVersionId,@Seq SequenceNo;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='158')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('158',N'LOT code rule lifecycle hardening: validate, per-version retire, renderer, legacy V1, immutable registrations');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='158';
GO
