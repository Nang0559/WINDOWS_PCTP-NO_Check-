/* Migration 159: LOT code rule scope by Department / Line, DAILY_SHIFT_MACHINE counter, own permission, default "Lo" drafts.
   Two identifiers stay separate:
     - LotNo   : 20-character internal LOT (existing generator, unchanged, canonical with MaterialLotId).
     - Lo code : business ProductionLotCode, rendered from a published rule, e.g. [{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}
                 -> 1.190519.1.2.1 (shift 1) or 190519.1.2.1 (administrative shift, no shift segment).
   Rule selection for a LOT: Site + LotType, then most specific of Part(4) + Department(2) + Line(1); empty = all.
   Apply after 158. SQL Server 2016+. Safe to re-run. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55594,N'Migration 159 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='158')
 THROW 55595,N'Apply migration 158 first.',1;
GO
/* ---------- 1. Rule scope columns + new reset scope ---------- */
IF COL_LENGTH(N'MES.FVN_LotCodeRule',N'DepartmentCode') IS NULL ALTER TABLE MES.FVN_LotCodeRule ADD DepartmentCode varchar(4) NULL;
IF COL_LENGTH(N'MES.FVN_LotCodeRule',N'LotLineCode') IS NULL ALTER TABLE MES.FVN_LotCodeRule ADD LotLineCode varchar(3) NULL;
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_LotRuleVersion_Reset' AND parent_object_id=OBJECT_ID(N'MES.FVN_LotCodeRuleVersion'))
 ALTER TABLE MES.FVN_LotCodeRuleVersion DROP CONSTRAINT CK_FVN_LotRuleVersion_Reset;
ALTER TABLE MES.FVN_LotCodeRuleVersion WITH CHECK ADD CONSTRAINT CK_FVN_LotRuleVersion_Reset
 CHECK(SequenceReset IN('DAILY','DAILY_SHIFT','DAILY_MACHINE','DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE','DAILY_SHIFT_MACHINE','GLOBAL'));
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_LotRule_Scope' AND parent_object_id=OBJECT_ID(N'MES.FVN_LotCodeRule'))
 ALTER TABLE MES.FVN_LotCodeRule WITH CHECK ADD CONSTRAINT CK_FVN_LotRule_Scope
 CHECK((DepartmentCode IS NULL OR LEN(DepartmentCode)=4) AND (LotLineCode IS NULL OR LEN(LotLineCode)=3));
GO
/* ---------- 2. Views (new columns appended) ---------- */
ALTER VIEW MES.vw_FVN_LotCodeRuleAdmin AS
SELECT r.SiteCode,r.RuleId,r.LotType,r.PartNo,r.RuleCode,r.RuleName,r.IsEnabled,
 v.RuleVersionId,v.VersionNo,v.RuleStatus,v.FormatTemplate,v.DateFormat,v.SequenceWidth,
 v.SequenceReset,v.EffectiveFrom,v.PublishedAtUtc,v.PublishedBy,
 v.ValidatedAtUtc,v.ValidatedBy,v.RetiredAtUtc,v.RetiredBy,r.DepartmentCode,r.LotLineCode
FROM MES.FVN_LotCodeRule r LEFT JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId WHERE r.IsEnabled=1;
GO
ALTER VIEW MES.vw_FVN_LotCodeRegistrationAdmin AS
SELECT g.SiteCode,g.PartNo,g.MaterialLotId,g.InternalLotNo,g.LotType,g.ProductionLotCode,
       g.RequestDate,g.ShiftCode,g.MachineCode,g.LotPurposeCode,g.SequenceNo,
       g.RuleId,r.RuleCode,g.RuleVersionId,v.VersionNo,g.RegisteredBy,g.RegisteredAtUtc,
       r.DepartmentCode AS RuleDepartmentCode,r.LotLineCode AS RuleLotLineCode
FROM MES.FVN_LotCodeRegistration g
JOIN MES.FVN_LotCodeRule r ON r.RuleId=g.RuleId
JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleVersionId=g.RuleVersionId;
GO
/* ---------- 3. Procedures (SaveDraft / ValidateCore / Publish / Register) ---------- */
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft
 @SiteCode nvarchar(30),@RuleId bigint=NULL,@RuleVersionId bigint=NULL,@LotType varchar(12),
 @PartNo nvarchar(100)=NULL,@RuleCode nvarchar(50),@RuleName nvarchar(150),@FormatTemplate nvarchar(300),
 @DateFormat varchar(12)='ddMMyy',@SequenceWidth tinyint=1,@SequenceReset varchar(24)='DAILY',
 @EffectiveFrom date=NULL,@Actor nvarchar(100),
 @DepartmentCode varchar(4)=NULL,@LotLineCode varchar(3)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N''),
 @RuleCode=NULLIF(LTRIM(RTRIM(@RuleCode)),N''),@RuleName=NULLIF(LTRIM(RTRIM(@RuleName)),N''),
 @FormatTemplate=NULLIF(LTRIM(RTRIM(@FormatTemplate)),N''),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 SET @LotType=UPPER(LTRIM(RTRIM(ISNULL(@LotType,''))));
 SELECT @DepartmentCode=NULLIF(LTRIM(RTRIM(@DepartmentCode)),''),@LotLineCode=NULLIF(LTRIM(RTRIM(@LotLineCode)),'');
 IF (@DepartmentCode IS NOT NULL AND LEN(@DepartmentCode)<>4) OR (@LotLineCode IS NOT NULL AND LEN(@LotLineCode)<>3)
  THROW 55591,N'DepartmentCode must be 4 characters and LotLineCode 3 characters (or empty = all).',1;
 IF @SiteCode=N'' OR @RuleCode IS NULL OR @RuleName IS NULL OR @FormatTemplate IS NULL OR @Actor IS NULL
  THROW 55462,N'Required rule fields are missing.',1;
 IF @RuleCode LIKE N'LEGACY20-%' THROW 55574,N'RuleCode prefix LEGACY20- is reserved for the legacy V1 rule.',1;
 IF @LotType NOT IN('RAW','WIP','FG','PACK') OR @DateFormat NOT IN('ddMMyy','yyMMdd','yyyyMMdd','MMddyy')
  THROW 55463,N'Invalid LotType or DateFormat.',1;
 IF @SequenceWidth NOT BETWEEN 1 AND 8 OR @SequenceReset NOT IN('DAILY','DAILY_SHIFT','DAILY_MACHINE','DAILY_PART','DAILY_PART_SHIFT','DAILY_PART_MACHINE','DAILY_SHIFT_MACHINE','GLOBAL')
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
  INSERT MES.FVN_LotCodeRule(SiteCode,LotType,PartNo,DepartmentCode,LotLineCode,RuleCode,RuleName,CreatedBy)
  VALUES(@SiteCode,@LotType,@PartNo,@DepartmentCode,@LotLineCode,@RuleCode,@RuleName,@Actor);
  SET @RuleId=SCOPE_IDENTITY();
 END
 ELSE
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WITH(UPDLOCK,HOLDLOCK) WHERE RuleId=@RuleId AND SiteCode=@SiteCode AND IsEnabled=1)
   THROW 55468,N'Rule not found/disabled.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion WHERE RuleId=@RuleId AND RuleStatus IN('PUBLISHED','RETIRED'))
     AND EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule WHERE RuleId=@RuleId
                AND (LotType<>@LotType OR ISNULL(PartNo,N'')<>ISNULL(@PartNo,N'')
                     OR ISNULL(DepartmentCode,'')<>ISNULL(@DepartmentCode,'') OR ISNULL(LotLineCode,'')<>ISNULL(@LotLineCode,'')))
   THROW 55487,N'Published rule scope (Site + LotType + PartNo + Department + Line) is immutable. Create a new rule for another scope.',1;
  UPDATE MES.FVN_LotCodeRule SET LotType=@LotType,PartNo=@PartNo,DepartmentCode=@DepartmentCode,LotLineCode=@LotLineCode,RuleCode=@RuleCode,RuleName=@RuleName,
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
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_ValidateCore
 @SiteCode nvarchar(30),@RuleVersionId bigint,@SampleCode nvarchar(300) OUTPUT,@MaxLength int OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @R bigint,@T nvarchar(300),@F varchar(12),@W tinyint,@Reset varchar(24),@Eff date,@S varchar(12),
  @Kind varchar(12),@Part nvarchar(100),@Dept varchar(4),@Line varchar(3);
 SELECT @R=v.RuleId,@T=v.FormatTemplate,@F=v.DateFormat,@W=v.SequenceWidth,@Reset=v.SequenceReset,@Eff=v.EffectiveFrom,
  @S=v.RuleStatus,@Kind=r.LotType,@Part=r.PartNo,@Dept=r.DepartmentCode,@Line=r.LotLineCode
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
 IF @Reset IN('DAILY_SHIFT','DAILY_PART_SHIFT','DAILY_SHIFT_MACHINE') AND @T NOT LIKE N'%{Shift}%'
  THROW 55578,N'Sequence resets per shift but the template has no {Shift}; codes of different shifts would collide.',1;
 IF @Reset IN('DAILY_MACHINE','DAILY_PART_MACHINE','DAILY_SHIFT_MACHINE') AND @T NOT LIKE N'%{Machine}%' AND @T NOT LIKE N'%{MachineNo}%'
  THROW 55579,N'Sequence resets per machine but the template has no machine segment; codes of different machines would collide.',1;
 DECLARE @MachineLen int=0;
 IF @T LIKE N'%{Machine}%' OR @T LIKE N'%{MachineNo}%'
 BEGIN
  SELECT @MachineLen=ISNULL(MAX(LEN(MachineCode4)),0) FROM MES.FVN_ProductionLotMachineCodeMap WHERE SiteCode=@SiteCode AND IsActive=1
    AND (@Dept IS NULL OR DepartmentCode=@Dept) AND (@Line IS NULL OR LotLineCode=@Line);
  IF @MachineLen=0 THROW 55580,N'Template uses the machine segment but the Site has no active machine mapping.',1;
 END;
 IF (@Dept IS NOT NULL OR @Line IS NOT NULL) AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap
   WHERE SiteCode=@SiteCode AND IsActive=1 AND (@Dept IS NULL OR DepartmentCode=@Dept) AND (@Line IS NULL OR LotLineCode=@Line))
  THROW 55592,N'Department/Line of the rule has no active LOT machine mapping in this Site.',1;
 /* Two published rules of one Site + LotType with the same text template and no PartNo/machine segment would issue the same codes. */
 IF @T NOT LIKE N'%{PartNo}%' AND @T NOT LIKE N'%{Machine}%' AND @T NOT LIKE N'%{MachineNo}%'
    AND EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v2 JOIN MES.FVN_LotCodeRule r2 ON r2.RuleId=v2.RuleId
               WHERE r2.SiteCode=@SiteCode AND r2.LotType=@Kind AND r2.IsEnabled=1 AND r2.RuleId<>@R
                 AND v2.RuleStatus='PUBLISHED' AND v2.FormatTemplate=@T AND v2.DateFormat=@F)
  THROW 55593,N'Another published rule of this Site + LotType uses the same template without {PartNo}/{Machine}; issued codes could collide.',1;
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
ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Publish @SiteCode nvarchar(30),@RuleVersionId bigint,@Actor nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
 BEGIN TRAN;
 DECLARE @R bigint,@S varchar(12),@Kind varchar(12),@Part nvarchar(100),@Eff date,@Dept varchar(4),@Line varchar(3);
 SELECT @R=v.RuleId,@S=v.RuleStatus,@Kind=r.LotType,@Part=r.PartNo,@Eff=v.EffectiveFrom,@Dept=r.DepartmentCode,@Line=r.LotLineCode
 FROM MES.FVN_LotCodeRuleVersion v WITH(UPDLOCK,HOLDLOCK) JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
 WHERE v.RuleVersionId=@RuleVersionId AND r.SiteCode=@SiteCode AND r.IsEnabled=1;
 IF @R IS NULL OR @S NOT IN('DRAFT','VALIDATED') OR @Actor IS NULL
  THROW 55473,N'Only enabled draft/validated rule may be published.',1;
 /* Publishing always re-runs validation, so a VALIDATED flag can never be stale. */
 DECLARE @Sample nvarchar(300),@Len int;
 EXEC MES.usp_FVN_LotCodeRule_ValidateCore @SiteCode=@SiteCode,@RuleVersionId=@RuleVersionId,@SampleCode=@Sample OUTPUT,@MaxLength=@Len OUTPUT;
 IF EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v JOIN MES.FVN_LotCodeRule r ON r.RuleId=v.RuleId
  WHERE v.RuleStatus='PUBLISHED' AND r.IsEnabled=1 AND r.SiteCode=@SiteCode AND r.LotType=@Kind
   AND ISNULL(r.PartNo,N'')=ISNULL(@Part,N'') AND ISNULL(r.DepartmentCode,'')=ISNULL(@Dept,'')
   AND ISNULL(r.LotLineCode,'')=ISNULL(@Line,'') AND r.RuleId<>@R AND v.EffectiveFrom<=@Eff)
  THROW 55476,N'Another published rule already covers this Site + LotType + Part + Department + Line scope.',1;
 UPDATE MES.FVN_LotCodeRuleVersion SET RuleStatus='PUBLISHED',PublishedAtUtc=SYSUTCDATETIME(),PublishedBy=@Actor,
  ValidatedAtUtc=ISNULL(ValidatedAtUtc,SYSUTCDATETIME()),ValidatedBy=ISNULL(ValidatedBy,@Actor),
  ModifiedBy=@Actor,ModifiedAtUtc=SYSUTCDATETIME() WHERE RuleVersionId=@RuleVersionId;
 COMMIT;
 SELECT @RuleVersionId RuleVersionId,'PUBLISHED' RuleStatus;
END;
GO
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
 @SeqDate date,@Scope nvarchar(300),@Seq bigint,@Code nvarchar(300),@Dept nvarchar(10),@Line nvarchar(10);
 SELECT @Site=SiteCode,@Part=PartNo,@Lot=LotNo,@Kind=LotType,@Date=ISNULL(@RequestDate,ManufacturedDate)
 FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
 IF @Site IS NULL THROW 55479,N'MaterialLotId not found.',1;
 SET @Date=ISNULL(@Date,CONVERT(date,GETDATE()));
 /* Department / line come from the production order that produced the LOT (empty for LOTs without one). */
 SELECT TOP(1) @Dept=o.DepartmentCode,@Line=o.LotLineCode FROM MES.FVN_ProductionLot pl
  JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId WHERE pl.MaterialLotId=@MaterialLotId;
 SELECT TOP(1) @Rule=r.RuleId,@Version=v.RuleVersionId,@T=v.FormatTemplate,@F=v.DateFormat,@W=v.SequenceWidth,@Reset=v.SequenceReset
 FROM MES.FVN_LotCodeRule r JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId
 WHERE r.SiteCode=@Site AND r.LotType=@Kind AND r.IsEnabled=1 AND (r.PartNo=@Part OR r.PartNo IS NULL)
 AND (r.DepartmentCode IS NULL OR r.DepartmentCode=@Dept) AND (r.LotLineCode IS NULL OR r.LotLineCode=@Line)
 AND v.RuleStatus='PUBLISHED' AND v.EffectiveFrom<=@Date
 /* most specific rule wins: Part(4) + Department(2) + Line(1), then newest effective version */
 ORDER BY (CASE WHEN r.PartNo=@Part THEN 4 ELSE 0 END+CASE WHEN r.DepartmentCode IS NOT NULL THEN 2 ELSE 0 END
          +CASE WHEN r.LotLineCode IS NOT NULL THEN 1 ELSE 0 END) DESC,v.EffectiveFrom DESC,v.VersionNo DESC;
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
 IF @Reset IN('DAILY_SHIFT','DAILY_PART_SHIFT','DAILY_SHIFT_MACHINE') SET @Scope+=N'|S:'+ISNULL(@ShiftCode,N'');
 IF @Reset IN('DAILY_MACHINE','DAILY_PART_MACHINE','DAILY_SHIFT_MACHINE') SET @Scope+=N'|M:'+ISNULL(@MachineCode,N'');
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
/* ---------- 4. Own permission MES.LOT_CODE_RULE (copied from MES.IFS_MAP_CENTER so current users keep access) ---------- */
IF OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NOT NULL AND OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NOT NULL
BEGIN
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @F TABLE (FunctionCode varchar(100) PRIMARY KEY, FunctionName nvarchar(200), SortOrder int, SourceFunction varchar(100));
    INSERT @F VALUES ('MES.LOT_CODE_RULE',N'Cấu hình quy tắc mã LOT (Lô)',87,'MES.IFS_MAP_CENTER');

    INSERT SEC.FunctionCatalog (FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
    SELECT f.FunctionCode,'MES',f.FunctionName,NULL,f.SortOrder,1
    FROM @F f WHERE NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

    INSERT SEC.RoleFunctionPermission (RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, f.FunctionCode, a.ActionCode, 1
    FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @F f
    WHERE r.RoleCode='SYSTEM_ADMIN'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);

    INSERT SEC.RoleFunctionPermission (RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, f.FunctionCode, p.ActionCode, p.IsAllowed
    FROM @F f JOIN SEC.RoleFunctionPermission p ON p.FunctionCode=f.SourceFunction AND p.ActionCode IN ('VIEW','EDIT')
    WHERE NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode=f.FunctionCode AND x.ActionCode=p.ActionCode);

    INSERT SEC.RoleDataScope (RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.RoleId, f.FunctionCode, s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM @F f JOIN SEC.RoleDataScope s ON s.FunctionCode=f.SourceFunction
    WHERE NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope x WHERE x.RoleId=s.RoleId AND x.FunctionCode=f.FunctionCode
                      AND x.ScopeType=s.ScopeType AND x.ScopeValue=s.ScopeValue AND ISNULL(x.SiteCode,N'')=ISNULL(s.SiteCode,N''));

    INSERT SEC.UserDataScope (UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.UserId, f.FunctionCode, s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM @F f JOIN SEC.UserDataScope s ON s.FunctionCode=f.SourceFunction
    WHERE NOT EXISTS (SELECT 1 FROM SEC.UserDataScope x WHERE x.UserId=s.UserId AND x.FunctionCode=f.FunctionCode
                      AND x.ScopeType=s.ScopeType AND x.ScopeValue=s.ScopeValue AND ISNULL(x.SiteCode,N'')=ISNULL(s.SiteCode,N''));
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH
END;
GO
/* ---------- 5. Default "Lo" rules as DRAFT (never published automatically) ----------
   Template [{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}; counter per date + shift + machine; width 3.
   Skipped for a Site + LotType that already has a non-legacy rule. Review, VALIDATE and PUBLISH in the screen. */
INSERT MES.FVN_LotCodeRule(SiteCode,LotType,PartNo,DepartmentCode,LotLineCode,RuleCode,RuleName,IsEnabled,CreatedBy)
SELECT s.SiteCode,t.LotType,NULL,NULL,NULL,N'LOT-DEFAULT-'+t.LotType,N'Lô '+t.LotType+N' mặc định theo Site',1,N'MIGRATION-159'
FROM dbo.FVN_PCTPSite s CROSS JOIN (VALUES('WIP'),('FG')) t(LotType)
WHERE s.IsActive=1
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRule r WHERE r.SiteCode=s.SiteCode AND r.LotType=t.LotType AND r.RuleCode NOT LIKE N'LEGACY20-%');
GO
INSERT MES.FVN_LotCodeRuleVersion(RuleId,VersionNo,RuleStatus,FormatTemplate,DateFormat,SequenceWidth,SequenceReset,EffectiveFrom,CreatedBy)
SELECT r.RuleId,1,'DRAFT',N'[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}','ddMMyy',3,'DAILY_SHIFT_MACHINE',CONVERT(date,GETDATE()),N'MIGRATION-159'
FROM MES.FVN_LotCodeRule r
WHERE r.RuleCode LIKE N'LOT-DEFAULT-%' AND r.CreatedBy=N'MIGRATION-159'
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotCodeRuleVersion v WHERE v.RuleId=r.RuleId);
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='159')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('159',N'LOT code rule scope by Department/Line, DAILY_SHIFT_MACHINE, MES.LOT_CODE_RULE permission, default Lo drafts');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='159';
GO
