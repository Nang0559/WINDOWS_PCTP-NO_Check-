/* Migration 160: LOT code scope must come from the Site master data (no free-typed Part / Department / Line / Shift / Machine).
   - MES.usp_FVN_LotCodeScope_Assert checks, for one Site, only the values that are given (NULL/empty = "all" / not given):
       Part       exists in IFS.FVN_InventoryPart of the Site                                  (55666)
       Department active in dbo.FVN_ProductionDepartment of the Site                          (55661)
       Line       active in dbo.FVN_ProductionLine of the Site                                (55662)
       Department + Line: the Department belongs to that Line                                 (55663)
       Shift      active in MES.FVN_ProductionShift of the Site                               (55664)
       Machine    active machine code in MES.FVN_ProductionLotMachineCodeMap of the Site,
                  and inside the Department + Line when those are given                       (55665)
   - MES.usp_FVN_LotCodeRule_SaveDraft (as defined in 159, unchanged otherwise) now calls it for Department + Line, so a rule
     can no longer be saved with a code that is only length-checked. Part keeps its own check (55466).
   - MES.usp_FVN_LotCode_Register is NOT changed (other flows call it); the LOT code screen calls the assert proc before registering.
   - Existing rules / machine-map rows are never rewritten. Result sets at the end list the ones that are outside the master data,
     so the master data can be completed before those rules are edited again.
   Apply after 159. SQL Server 2012+ (stub + ALTER only). Safe to re-run. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55660,N'Migration 160 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='159')
 THROW 55667,N'Apply migration 159 first.',1;
GO
/* ---------- 1. Scope assertion ---------- */
IF OBJECT_ID(N'MES.usp_FVN_LotCodeScope_Assert',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotCodeScope_Assert AS RETURN;');
GO
ALTER PROCEDURE MES.usp_FVN_LotCodeScope_Assert
 @SiteCode nvarchar(30),@PartNo nvarchar(100)=NULL,@DepartmentCode varchar(4)=NULL,@LotLineCode varchar(3)=NULL,
 @ShiftCode nvarchar(20)=NULL,@MachineCode nvarchar(40)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 SELECT @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),@PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N''),
  @DepartmentCode=NULLIF(LTRIM(RTRIM(@DepartmentCode)),''),@LotLineCode=NULLIF(LTRIM(RTRIM(@LotLineCode)),''),
  @ShiftCode=NULLIF(LTRIM(RTRIM(@ShiftCode)),N''),@MachineCode=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');
 IF @SiteCode=N'' THROW 55668,N'SiteCode is required.',1;
 IF @PartNo IS NOT NULL AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
  THROW 55666,N'PartNo is not an IFS Inventory Part of this Site. Choose it from the Part list.',1;
 IF @LotLineCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionLine WHERE SiteCode=@SiteCode AND LineCode=@LotLineCode AND IsActive=1)
  THROW 55662,N'Line is not an active production line of this Site. Choose it from the Line list.',1;
 IF @DepartmentCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment WHERE SiteCode=@SiteCode AND DepartmentCode=@DepartmentCode AND IsActive=1)
  THROW 55661,N'Department is not an active production department of this Site. Choose it from the Department list.',1;
 IF @DepartmentCode IS NOT NULL AND @LotLineCode IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment WHERE SiteCode=@SiteCode AND DepartmentCode=@DepartmentCode AND LineCode=@LotLineCode)
  THROW 55663,N'Department does not belong to the chosen Line.',1;
 IF @ShiftCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionShift WHERE SiteCode=@SiteCode AND ShiftCode=@ShiftCode AND IsActive=1)
  THROW 55664,N'Shift is not an active shift of this Site. Choose it from the Shift list.',1;
 IF @MachineCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap
   WHERE SiteCode=@SiteCode AND IsActive=1 AND RTRIM(MachineCode4)=@MachineCode
     AND (@DepartmentCode IS NULL OR DepartmentCode=@DepartmentCode) AND (@LotLineCode IS NULL OR LotLineCode=@LotLineCode))
  THROW 55665,N'Machine is not an active LOT machine code of this Site (inside the chosen Department / Line). Choose it from the Machine list.',1;
END;
GO
/* ---------- 2. SaveDraft: same as 159 plus the scope assertion ---------- */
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
 /* Migration 160: Department / Line must be active in the Site master and the Department must belong to the chosen Line. */
 EXEC MES.usp_FVN_LotCodeScope_Assert @SiteCode=@SiteCode,@DepartmentCode=@DepartmentCode,@LotLineCode=@LotLineCode;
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
/* ---------- 3. Report (read only): data outside the master that will be refused the next time it is edited ---------- */
SELECT N'RULE_SCOPE_NOT_IN_MASTER' AS Finding,r.SiteCode,r.RuleCode,r.DepartmentCode,r.LotLineCode
FROM MES.FVN_LotCodeRule r
WHERE r.IsEnabled=1
  AND ((r.LotLineCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionLine l WHERE l.SiteCode=r.SiteCode AND l.LineCode=r.LotLineCode AND l.IsActive=1))
    OR (r.DepartmentCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment d WHERE d.SiteCode=r.SiteCode AND d.DepartmentCode=r.DepartmentCode AND d.IsActive=1))
    OR (r.DepartmentCode IS NOT NULL AND r.LotLineCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment d WHERE d.SiteCode=r.SiteCode AND d.DepartmentCode=r.DepartmentCode AND d.LineCode=r.LotLineCode)));
SELECT N'MACHINE_MAP_NOT_IN_MASTER' AS Finding,m.SiteCode,m.DepartmentCode,m.LotLineCode,RTRIM(m.MachineCode4) AS MachineCode
FROM MES.FVN_ProductionLotMachineCodeMap m
WHERE m.IsActive=1
  AND (NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionLine l WHERE l.SiteCode=m.SiteCode AND l.LineCode=m.LotLineCode AND l.IsActive=1)
    OR NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment d WHERE d.SiteCode=m.SiteCode AND d.DepartmentCode=m.DepartmentCode AND d.IsActive=1)
    OR NOT EXISTS(SELECT 1 FROM dbo.FVN_ProductionDepartment d WHERE d.SiteCode=m.SiteCode AND d.DepartmentCode=m.DepartmentCode AND d.LineCode=m.LotLineCode));
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='160')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('160',N'LOT code scope from Site master data: usp_FVN_LotCodeScope_Assert + SaveDraft guard for Department/Line');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='160';
GO
