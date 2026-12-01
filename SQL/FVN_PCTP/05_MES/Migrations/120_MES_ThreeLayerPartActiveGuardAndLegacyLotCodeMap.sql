/*
 Migration 120:
 - Fail closed when a Sales Part is inactive/removed from IFS before it can resolve a customer part.
 - Preserve the legacy 20-character production LOT key by explicitly mapping each Site + factory Inventory Part
   to its historical 5-digit ItemId segment. No mapping is guessed from CustomerPartNo.
 - Provide an audit view for BOM references. BOM parent/component keys must be IFS Inventory Part, not CustomerPartNo.
 Apply after 106 and 119 in FVN_PCTP. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 55400, 'Migration 120 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 55401, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='106')
    THROW 55402, 'Migration 106 must be applied before 120.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='119')
    THROW 55403, 'Migration 119 must be applied before 120.', 1;
IF OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NULL
    THROW 55404, 'IFS.FVN_InventoryPart is missing.', 1;

/* IFS Sales Part is selectable only when its IFS active indicator says active.
   ACTIVEIND_DB normally syncs as Y/N; accept known affirmative representations,
   and reject known inactive statuses. Unknown/NULL ActivePart fails closed. */
DECLARE @fn nvarchar(max), @patched nvarchar(max);
SET @fn = OBJECT_DEFINITION(OBJECT_ID(N'MES.fn_FVN_StockPartCandidates', N'IF'));
IF @fn IS NULL THROW 55405, 'MES.fn_FVN_StockPartCandidates is missing; apply migration 106 first.', 1;

IF CHARINDEX(N'ISNULL(sp.ActivePart', @fn)=0
BEGIN
    SET @patched = REPLACE
    (
        @fn,
        N'sp.IsPresentInIfs = 1',
        N'sp.IsPresentInIfs = 1
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart, N'''')))) IN (N''Y'', N''YES'', N''1'', N''TRUE'', N''ACTIVE'')
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus, N'''')))) NOT IN (N''N'', N''NO'', N''0'', N''FALSE'', N''INACTIVE'', N''OBSOLETE'', N''BLOCKED'', N''CLOSED'')'
    );
    IF @patched = @fn
        THROW 55406, 'Could not patch Sales Part active-state predicate; source definition differs. Stop and review.', 1;
    SET @patched = REPLACE(@patched, N'CREATE OR ALTER FUNCTION', N'ALTER FUNCTION');
    SET @patched = REPLACE(@patched, N'CREATE FUNCTION', N'ALTER FUNCTION');
    EXEC sys.sp_executesql @patched;
END;
GO

/* Existing deployments may have migration 106 already recorded; patch its view as well. */
DECLARE @view nvarchar(max), @viewPatched nvarchar(max);
SET @view=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_SalesPartInventoryVariantAdmin',N'V'));
IF @view IS NULL THROW 55417, 'MES.vw_FVN_SalesPartInventoryVariantAdmin is missing.', 1;
IF CHARINDEX(N'ISNULL(sp.ActivePart',@view)=0
BEGIN
    SET @viewPatched=REPLACE
    (
        @view,
        N'sp.IsPresentInIfs = 1',
        N'sp.IsPresentInIfs = 1
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart, N'''')))) IN (N''Y'', N''YES'', N''1'', N''TRUE'', N''ACTIVE'')
          AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus, N'''')))) NOT IN (N''N'', N''NO'', N''0'', N''FALSE'', N''INACTIVE'', N''OBSOLETE'', N''BLOCKED'', N''CLOSED'')'
    );
    IF @viewPatched=@view THROW 55418, 'Could not patch Sales Part variant admin view; source definition differs.', 1;
    SET @viewPatched=REPLACE(@viewPatched,N'CREATE VIEW',N'ALTER VIEW');
    EXEC sys.sp_executesql @viewPatched;
END;
GO

/* Apply the same active-state rule to MES variant administration/save validation. */
DECLARE @proc nvarchar(max), @procPatched nvarchar(max);
SET @proc = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_SalesPartInventoryVariant_Save', N'P'));
IF @proc IS NULL THROW 55407, 'MES.usp_FVN_SalesPartInventoryVariant_Save is missing.', 1;
IF CHARINDEX(N'ISNULL(ActivePart',@proc)=0
BEGIN
    SET @procPatched = REPLACE
    (
        @proc,
        N'AND IsPresentInIfs = 1',
        N'AND IsPresentInIfs = 1
                     AND UPPER(LTRIM(RTRIM(ISNULL(ActivePart, N'''')))) IN (N''Y'', N''YES'', N''1'', N''TRUE'', N''ACTIVE'')
                     AND UPPER(LTRIM(RTRIM(ISNULL(SalesPartStatus, N'''')))) NOT IN (N''N'', N''NO'', N''0'', N''FALSE'', N''INACTIVE'', N''OBSOLETE'', N''BLOCKED'', N''CLOSED'')'
    );
    IF @procPatched = @proc
        THROW 55408, 'Could not patch Sales Part variant save guard; source definition differs. Stop and review.', 1;
    SET @procPatched = REPLACE(@procPatched, N'CREATE OR ALTER PROCEDURE', N'ALTER PROCEDURE');
    SET @procPatched = REPLACE(@procPatched, N'CREATE PROCEDURE', N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @procPatched;
END;
GO

/* Historical ItemId5 mapping. This is intentionally NOT auto-derived from customer or Sales Part codes. */
IF OBJECT_ID(N'MES.FVN_ProductionLotItemCodeMap', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ProductionLotItemCodeMap
    (
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        LegacyItemId5 char(5) NOT NULL,
        Reason nvarchar(500) NULL,
        CreatedBy nvarchar(100) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LotItemCodeMap_Created DEFAULT(SYSUTCDATETIME()),
        ModifiedBy nvarchar(100) NULL,
        ModifiedAtUtc datetime2(3) NULL,
        CONSTRAINT PK_FVN_ProductionLotItemCodeMap PRIMARY KEY(SiteCode,PartNo),
        CONSTRAINT UQ_FVN_ProductionLotItemCodeMap_LegacyId UNIQUE(SiteCode,LegacyItemId5),
        CONSTRAINT FK_FVN_ProductionLotItemCodeMap_InventoryPart
            FOREIGN KEY(SiteCode,PartNo) REFERENCES IFS.FVN_InventoryPart(SiteCode,PartNo),
        CONSTRAINT CK_FVN_ProductionLotItemCodeMap_Digits
            CHECK(LegacyItemId5 LIKE '[0-9][0-9][0-9][0-9][0-9]')
    );
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionLotItemCodeMap_Save', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionLotItemCodeMap_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionLotItemCodeMap_Save
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @LegacyItemId5 varchar(5),
    @Reason nvarchar(500),
    @UserName nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
    SET @LegacyItemId5=LTRIM(RTRIM(ISNULL(@LegacyItemId5,'')));
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @UserName=NULLIF(LTRIM(RTRIM(@UserName)),N'');
    IF @SiteCode=N'' OR @PartNo=N'' OR @UserName IS NULL
        THROW 55409,N'SiteCode, Inventory Part and audit user are required.',1;
    IF LEN(@LegacyItemId5)<>5 OR @LegacyItemId5 LIKE '%[^0-9]%'
        THROW 55410,N'LegacyItemId5 must be exactly five digits, including leading zeroes.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 55411,N'Inventory Part is not present in IFS for this Site.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLotItemCodeMap
              WHERE SiteCode=@SiteCode AND LegacyItemId5=@LegacyItemId5 AND PartNo<>@PartNo)
        THROW 55412,N'This historical ItemId5 is already assigned to another Inventory Part in this Site.',1;

    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLotItemCodeMap WITH(UPDLOCK,HOLDLOCK)
              WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        UPDATE MES.FVN_ProductionLotItemCodeMap
           SET LegacyItemId5=@LegacyItemId5,Reason=@Reason,
               ModifiedBy=@UserName,ModifiedAtUtc=SYSUTCDATETIME()
         WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
    ELSE
        INSERT MES.FVN_ProductionLotItemCodeMap(SiteCode,PartNo,LegacyItemId5,Reason,CreatedBy)
        VALUES(@SiteCode,@PartNo,@LegacyItemId5,@Reason,@UserName);
    COMMIT TRANSACTION;
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_ProductionLotItemCodeMapAdmin', N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionLotItemCodeMapAdmin;
GO
CREATE VIEW MES.vw_FVN_ProductionLotItemCodeMapAdmin
AS
SELECT m.SiteCode,m.PartNo,ip.Description,m.LegacyItemId5,m.Reason,m.CreatedBy,m.CreatedAtUtc,m.ModifiedBy,m.ModifiedAtUtc,
       sp.CatalogNo,xr.CustomerNo,xr.CustomerPartNo,
       CASE WHEN m.LegacyItemId5 IS NULL THEN 'MISSING_LEGACY_ITEM_ID' ELSE 'OK' END AS MapStatus
FROM MES.FVN_ProductionLotItemCodeMap m
JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=m.SiteCode AND ip.PartNo=m.PartNo
LEFT JOIN IFS.FVN_SalesPart sp ON sp.SiteCode=m.SiteCode AND sp.InventoryPartNo=m.PartNo AND sp.IsPresentInIfs=1
LEFT JOIN IFS.FVN_SalesPartCrossReference xr ON xr.SiteCode=sp.SiteCode AND xr.CatalogNo=sp.CatalogNo AND xr.IsPresentInIfs=1;
GO

/* Historical final four-character machine segment.
   Existing production order creation supplies LotLineCode + DepartmentCode; this map resolves that pair
   to the exact old four-character MachineCode. The machine segment is not derived from the customer part. */
IF OBJECT_ID(N'MES.FVN_ProductionLotMachineCodeMap',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ProductionLotMachineCodeMap
    (
        SiteCode nvarchar(30) NOT NULL,
        LotLineCode varchar(3) NOT NULL,
        DepartmentCode varchar(4) NOT NULL,
        MachineCode4 char(4) NOT NULL,
        IsActive bit NOT NULL CONSTRAINT DF_FVN_LotMachineMap_Active DEFAULT(1),
        Reason nvarchar(500) NULL,
        CreatedBy nvarchar(100) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LotMachineMap_Created DEFAULT(SYSUTCDATETIME()),
        ModifiedBy nvarchar(100) NULL,
        ModifiedAtUtc datetime2(3) NULL,
        CONSTRAINT PK_FVN_ProductionLotMachineCodeMap PRIMARY KEY(SiteCode,LotLineCode,DepartmentCode),
        CONSTRAINT FK_FVN_ProductionLotMachineCodeMap_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_ProductionLotMachineCodeMap_Line CHECK(LEN(LotLineCode)=3),
        CONSTRAINT CK_FVN_ProductionLotMachineCodeMap_Dept CHECK(LEN(DepartmentCode)=4),
        CONSTRAINT CK_FVN_ProductionLotMachineCodeMap_Machine CHECK(LEN(MachineCode4)=4)
    );
END;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionLotMachineCodeMap')
               AND name=N'UQ_FVN_ProductionLotMachineCodeMap_Machine')
    CREATE UNIQUE INDEX UQ_FVN_ProductionLotMachineCodeMap_Machine
        ON MES.FVN_ProductionLotMachineCodeMap(SiteCode,LotLineCode,MachineCode4);
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionLotMachineCodeMap_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionLotMachineCodeMap_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionLotMachineCodeMap_Save
    @SiteCode nvarchar(30),
    @LotLineCode varchar(3),
    @DepartmentCode varchar(4),
    @MachineCode4 varchar(4),
    @IsActive bit,
    @Reason nvarchar(500),
    @UserName nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @LotLineCode=LTRIM(RTRIM(ISNULL(@LotLineCode,'')));
    SET @DepartmentCode=LTRIM(RTRIM(ISNULL(@DepartmentCode,'')));
    SET @MachineCode4=LTRIM(RTRIM(ISNULL(@MachineCode4,'')));
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @UserName=NULLIF(LTRIM(RTRIM(@UserName)),N'');
    IF @SiteCode=N'' OR LEN(@LotLineCode)<>3 OR LEN(@DepartmentCode)<>4 OR LEN(@MachineCode4)<>4
       OR @IsActive IS NULL OR @UserName IS NULL
        THROW 55419,N'Site, LotLine(3), Department(4), MachineCode(4), active status and audit user are required.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLotCodeMap
                  WHERE SiteCode=@SiteCode AND LotLineCode=@LotLineCode AND DepartmentCode=@DepartmentCode AND IsActive=1)
        THROW 55420,N'Active production line LOT mapping for Site + Line + Department is required first.',1;

    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap WITH(UPDLOCK,HOLDLOCK)
              WHERE SiteCode=@SiteCode AND LotLineCode=@LotLineCode AND DepartmentCode=@DepartmentCode)
        UPDATE MES.FVN_ProductionLotMachineCodeMap
           SET MachineCode4=@MachineCode4,IsActive=@IsActive,Reason=@Reason,
               ModifiedBy=@UserName,ModifiedAtUtc=SYSUTCDATETIME()
         WHERE SiteCode=@SiteCode AND LotLineCode=@LotLineCode AND DepartmentCode=@DepartmentCode;
    ELSE
        INSERT MES.FVN_ProductionLotMachineCodeMap
            (SiteCode,LotLineCode,DepartmentCode,MachineCode4,IsActive,Reason,CreatedBy)
        VALUES(@SiteCode,@LotLineCode,@DepartmentCode,@MachineCode4,@IsActive,@Reason,@UserName);
    COMMIT TRANSACTION;
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_ProductionLotMachineCodeMapAdmin',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionLotMachineCodeMapAdmin;
GO
CREATE VIEW MES.vw_FVN_ProductionLotMachineCodeMapAdmin
AS
SELECT m.SiteCode,m.LotLineCode,m.DepartmentCode,m.MachineCode4,m.IsActive,m.Reason,
       m.CreatedBy,m.CreatedAtUtc,m.ModifiedBy,m.ModifiedAtUtc
FROM MES.FVN_ProductionLotMachineCodeMap m;
GO

/* 20-character contract: YYMMDD(6) + legacy ItemId(5) + Shift(2) + LotLine(3) + MachineCode(4) = 20.
   @DepartmentCode is retained as the machine-map lookup key for existing production callers. */
IF OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_BuildProductionLotNo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_BuildProductionLotNo
    @RequestDate date,
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @ShiftCode nvarchar(20),
    @LineCode varchar(3),
    @DepartmentCode varchar(4),
    @LotNo char(20) OUTPUT,
    @ItemId5 char(5) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MachineCode4 char(4);
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
    SET @ShiftCode=LTRIM(RTRIM(ISNULL(@ShiftCode,N'')));
    SET @LineCode=LTRIM(RTRIM(ISNULL(@LineCode,'')));
    SET @DepartmentCode=LTRIM(RTRIM(ISNULL(@DepartmentCode,'')));
    IF @RequestDate IS NULL OR @SiteCode=N'' OR @PartNo=N''
        THROW 55413,N'RequestDate, SiteCode and Inventory Part are required for production LOT.',1;
    IF LEN(@ShiftCode)<>2 OR LEN(@LineCode)<>3 OR LEN(@DepartmentCode)<>4
        THROW 55414,N'Legacy LOT segment lengths must be Shift=2, Line=3, Department lookup=4.',1;
    SELECT @ItemId5=LegacyItemId5
    FROM MES.FVN_ProductionLotItemCodeMap
    WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
    IF @ItemId5 IS NULL
        THROW 55415,N'Historical ItemId5 is not configured for this Site + Inventory Part. Configure MES.FVN_ProductionLotItemCodeMap before production.',1;
    SELECT @MachineCode4=MachineCode4
    FROM MES.FVN_ProductionLotMachineCodeMap
    WHERE SiteCode=@SiteCode AND LotLineCode=@LineCode AND DepartmentCode=@DepartmentCode AND IsActive=1;
    IF @MachineCode4 IS NULL
        THROW 55421,N'Legacy MachineCode4 is not configured for this Site + LotLine + Department. Configure MES.FVN_ProductionLotMachineCodeMap before production.',1;
    SET @LotNo=CONVERT(char(6),@RequestDate,12)+@ItemId5+CONVERT(char(2),@ShiftCode)+@LineCode+@MachineCode4;
    IF LEN(@LotNo)<>20
        THROW 55416,N'Generated production LOT is not exactly 20 characters.',1;
END;
GO

/* Audit every BOM key against the Inventory Part master. Do not update IFS mirrors here:
   ambiguous customer/Sales Part codes must be corrected at IFS source, not guessed. */
IF OBJECT_ID(N'MES.vw_FVN_BomInventoryPartAudit', N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_BomInventoryPartAudit;
GO
CREATE VIEW MES.vw_FVN_BomInventoryPartAudit
AS
SELECT 'BOM_HEADER_PRODUCT' AS ReferenceKind,h.SiteCode,h.PartNo AS ReferencedCode,
       CONVERT(nvarchar(100),NULL) AS ParentPartNo,
       CONVERT(bit,CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END) AS IsInventoryPart,
       sp.CatalogNo AS PossibleSalesPart,sp.InventoryPartNo AS SuggestedInventoryPartNo
FROM IFS.FVN_BomHeader h
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=h.PartNo
LEFT JOIN IFS.FVN_SalesPart sp ON sp.SiteCode=h.SiteCode AND sp.CatalogNo=h.PartNo AND sp.IsPresentInIfs=1
UNION ALL
SELECT 'BOM_COMPONENT_PARENT',c.SiteCode,c.PartNo,NULL,
       CONVERT(bit,CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END),sp.CatalogNo,sp.InventoryPartNo
FROM IFS.FVN_BomComponent c
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.SiteCode AND ip.PartNo=c.PartNo
LEFT JOIN IFS.FVN_SalesPart sp ON sp.SiteCode=c.SiteCode AND sp.CatalogNo=c.PartNo AND sp.IsPresentInIfs=1
UNION ALL
SELECT 'BOM_COMPONENT_MATERIAL',c.SiteCode,c.ComponentPartNo,c.PartNo,
       CONVERT(bit,CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END),sp.CatalogNo,sp.InventoryPartNo
FROM IFS.FVN_BomComponent c
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.SiteCode AND ip.PartNo=c.ComponentPartNo
LEFT JOIN IFS.FVN_SalesPart sp ON sp.SiteCode=c.SiteCode AND sp.CatalogNo=c.ComponentPartNo AND sp.IsPresentInIfs=1;
GO

/* If the old structure was keyed by a customer part, report all possible mappings.
   The BOM has no customer context; only a single distinct Inventory Part is a safe suggestion. */
IF OBJECT_ID(N'MES.vw_FVN_BomCustomerPartCandidateAudit',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_BomCustomerPartCandidateAudit;
GO
CREATE VIEW MES.vw_FVN_BomCustomerPartCandidateAudit
AS
WITH BomCodes AS
(
    SELECT 'BOM_HEADER_PRODUCT' AS ReferenceKind,SiteCode,PartNo AS ReferencedCode
    FROM IFS.FVN_BomHeader
    UNION
    SELECT 'BOM_COMPONENT_PARENT',SiteCode,PartNo
    FROM IFS.FVN_BomComponent
    UNION
    SELECT 'BOM_COMPONENT_MATERIAL',SiteCode,ComponentPartNo
    FROM IFS.FVN_BomComponent
)
SELECT b.SiteCode,b.ReferenceKind,b.ReferencedCode,
       COUNT(DISTINCT xr.CustomerNo) AS CustomerCount,
       COUNT(DISTINCT sp.InventoryPartNo) AS CandidateInventoryPartCount,
       CASE WHEN COUNT(DISTINCT sp.InventoryPartNo)=1 THEN MIN(sp.InventoryPartNo) ELSE NULL END AS UniqueCandidateInventoryPartNo,
       CASE WHEN COUNT(DISTINCT sp.InventoryPartNo)=0 THEN 'NO_CUSTOMER_PART_MAPPING'
            WHEN COUNT(DISTINCT sp.InventoryPartNo)>1 THEN 'AMBIGUOUS_CUSTOMER_PART_MAPPING'
            ELSE 'UNIQUE_FACTORY_PART_CANDIDATE' END AS CandidateStatus
FROM BomCodes b
LEFT JOIN IFS.FVN_SalesPartCrossReference xr
  ON xr.SiteCode=b.SiteCode AND xr.IsPresentInIfs=1
 AND UPPER(LTRIM(RTRIM(ISNULL(xr.CustomerPartNo,N''))))=UPPER(LTRIM(RTRIM(ISNULL(b.ReferencedCode,N''))))
LEFT JOIN IFS.FVN_SalesPart sp
  ON sp.SiteCode=xr.SiteCode AND sp.CatalogNo=xr.CatalogNo AND sp.IsPresentInIfs=1
 AND UPPER(LTRIM(RTRIM(ISNULL(sp.ActivePart,N'')))) IN (N'Y',N'YES',N'1',N'TRUE',N'ACTIVE')
 AND UPPER(LTRIM(RTRIM(ISNULL(sp.SalesPartStatus,N'')))) NOT IN (N'N',N'NO',N'0',N'FALSE',N'INACTIVE',N'OBSOLETE',N'BLOCKED',N'CLOSED')
LEFT JOIN IFS.FVN_InventoryPart ip
  ON ip.SiteCode=sp.SiteCode AND ip.PartNo=sp.InventoryPartNo
GROUP BY b.SiteCode,b.ReferenceKind,b.ReferencedCode;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='120')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('120',N'Active IFS Sales Part resolution; legacy ItemId5 mapping for 20-character production LOT; BOM Inventory Part audit');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='120';
GO
