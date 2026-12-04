/*
 Migration 177: MES-side management of IFS Sales Part and Sales Part Cross Reference (PC-TP only, never written back to IFS).

 IFS.FVN_SalesPart (097) and IFS.FVN_SalesPartCrossReference (097) stay read-only mirrors of IFS. This migration adds a MES layer on top
 of them, the same way 175 does for Production Line by Part. The 3-layer part model is unchanged:
   customer code (Cross Reference CustomerPartNo) -> sales code (Sales Part CatalogNo) -> factory code (Inventory Part).

 1. MES.FVN_SalesPartOverride              one row per (SiteCode, CatalogNo) the user changed in PC-TP.
      ALLOW = PC-TP uses this Sales Part with the stated InventoryPartNo (adds a Sales Part IFS does not have, re-activates an
              inactive one, or re-points the factory part). BLOCK = PC-TP ignores the IFS Sales Part.
 2. MES.FVN_SalesPartCrossRefOverride      one row per (SiteCode, CustomerNo, CatalogNo, CustomerPartNo).
      ALLOW = this customer code is accepted for the Sales Part although IFS does not list that exact code.
      BLOCK = PC-TP ignores the IFS Cross Reference row. Removing an override returns the row to what IFS says.
 3. MES.FVN_SalesPartOverrideAudit / MES.FVN_SalesPartCrossRefOverrideAudit   who set / removed what, when and why (append only).
 4. MES.vw_FVN_SalesPartEffective / MES.vw_FVN_SalesPartCrossReferenceEffective   IFS mirror + overrides, for the admin screen.
    MES.vw_FVN_SalesPartRuntime / MES.vw_FVN_SalesPartCrossReferenceRuntime       only effective rows, same columns as the IFS
    mirrors (IsPresentInIfs is constant 1), so a consumer is switched by changing the table name only.
 5. MES.usp_FVN_SalesPartOverride_Set / _Remove and MES.usp_FVN_SalesPartCrossRefOverride_Set / _Remove   validated writes with audit.
 6. MES.fn_FVN_StockPartCandidates (106 + 120) is patched in place to read the runtime views. It is the single source of
    MES.fn_FVN_DeliveryPartCheck (delivery QR scan, migration 176) and MES.usp_FVN_DeliveryPartKey_Resolve.
 7. SEC function MES.SALES_PART_OVERRIDE   VIEW / CREATE, scope SITE; VIEW and data scopes carried forward from MES.IFS_MAP_CENTER.

 Objects NOT switched (still read the IFS mirror): 097 status / resolve views, 098 compare, 101, 103-105, 120 audit views, 122.
 A MES-only Cross Reference pair (CustomerNo + CatalogNo that IFS does not list) cannot be stored in dbo.FVN_LUUPHIEUGIAOHANG
 while FK_FVN_LUU_CrossRef (migration 100) exists; the admin view exposes IfsPairPresent so the screen can warn.
 Apply after 176, in FVN_PCTP. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 59320, 'Migration 177 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59321, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '176')
    THROW 59322, 'Migration 176 must be applied before 177.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '120')
    THROW 59323, 'Migration 120 must be applied before 177.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
    THROW 59324, 'IFS.FVN_SalesPart / IFS.FVN_SalesPartCrossReference are missing (migration 097).', 1;
IF OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL
    THROW 59325, 'IFS.FVN_InventoryPart is missing.', 1;
IF OBJECT_ID(N'MES.fn_FVN_StockPartCandidates', N'IF') IS NULL
    THROW 59326, 'MES.fn_FVN_StockPartCandidates is missing (migration 106).', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
    THROW 59327, 'RBAC objects are missing. Apply security migrations first.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '177')
    RETURN;   /* same batch as the work below: RETURN must skip it (a GO here would let the next batch run again) */

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. Sales Part override */
    IF OBJECT_ID(N'MES.FVN_SalesPartOverride', N'U') IS NULL
        CREATE TABLE MES.FVN_SalesPartOverride
        (
            SiteCode        nvarchar(30)  NOT NULL,
            CatalogNo       nvarchar(100) NOT NULL,
            OverrideAction  varchar(5)    NOT NULL,
            InventoryPartNo nvarchar(100) NULL,
            Reason          nvarchar(400) NOT NULL,
            CreatedBy       nvarchar(100) NOT NULL,
            CreatedAtUtc    datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPOverride_Created DEFAULT (SYSUTCDATETIME()),
            UpdatedBy       nvarchar(100) NOT NULL,
            UpdatedAtUtc    datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPOverride_Updated DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_MES_FVN_SalesPartOverride PRIMARY KEY (SiteCode, CatalogNo),
            CONSTRAINT CK_MES_FVN_SalesPartOverride_Action CHECK (OverrideAction IN ('ALLOW', 'BLOCK')),
            CONSTRAINT CK_MES_FVN_SalesPartOverride_Part CHECK (OverrideAction <> 'ALLOW' OR NULLIF(LTRIM(RTRIM(InventoryPartNo)), N'') IS NOT NULL),
            CONSTRAINT CK_MES_FVN_SalesPartOverride_Reason CHECK (LEN(LTRIM(RTRIM(Reason))) > 0)
        );

    IF OBJECT_ID(N'MES.FVN_SalesPartOverrideAudit', N'U') IS NULL
        CREATE TABLE MES.FVN_SalesPartOverrideAudit
        (
            AuditId         bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_MES_FVN_SalesPartOverrideAudit PRIMARY KEY,
            SiteCode        nvarchar(30)  NOT NULL,
            CatalogNo       nvarchar(100) NOT NULL,
            ChangeType      varchar(10)   NOT NULL,   /* SET | REMOVE */
            OverrideAction  varchar(5)    NULL,
            InventoryPartNo nvarchar(100) NULL,
            Reason          nvarchar(400) NULL,
            ChangedBy       nvarchar(100) NOT NULL,
            ChangedAtUtc    datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPOverrideAudit_At DEFAULT (SYSUTCDATETIME())
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'MES.FVN_SalesPartOverrideAudit') AND name = N'IX_MES_FVN_SPOverrideAudit_Key')
        CREATE INDEX IX_MES_FVN_SPOverrideAudit_Key ON MES.FVN_SalesPartOverrideAudit (SiteCode, CatalogNo, AuditId);

    /* ---------------------------------------------------------------- 2. Cross Reference override */
    IF OBJECT_ID(N'MES.FVN_SalesPartCrossRefOverride', N'U') IS NULL
        CREATE TABLE MES.FVN_SalesPartCrossRefOverride
        (
            SiteCode       nvarchar(30)  NOT NULL,
            CustomerNo     nvarchar(30)  NOT NULL,
            CatalogNo      nvarchar(100) NOT NULL,
            CustomerPartNo nvarchar(100) NOT NULL,
            OverrideAction varchar(5)    NOT NULL,
            Reason         nvarchar(400) NOT NULL,
            CreatedBy      nvarchar(100) NOT NULL,
            CreatedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPCROverride_Created DEFAULT (SYSUTCDATETIME()),
            UpdatedBy      nvarchar(100) NOT NULL,
            UpdatedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPCROverride_Updated DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_MES_FVN_SalesPartCrossRefOverride PRIMARY KEY (SiteCode, CustomerNo, CatalogNo, CustomerPartNo),
            CONSTRAINT CK_MES_FVN_SalesPartCrossRefOverride_Action CHECK (OverrideAction IN ('ALLOW', 'BLOCK')),
            CONSTRAINT CK_MES_FVN_SalesPartCrossRefOverride_Part CHECK (LEN(LTRIM(RTRIM(CustomerPartNo))) > 0),
            CONSTRAINT CK_MES_FVN_SalesPartCrossRefOverride_Reason CHECK (LEN(LTRIM(RTRIM(Reason))) > 0)
        );

    IF OBJECT_ID(N'MES.FVN_SalesPartCrossRefOverrideAudit', N'U') IS NULL
        CREATE TABLE MES.FVN_SalesPartCrossRefOverrideAudit
        (
            AuditId        bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_MES_FVN_SalesPartCrossRefOverrideAudit PRIMARY KEY,
            SiteCode       nvarchar(30)  NOT NULL,
            CustomerNo     nvarchar(30)  NOT NULL,
            CatalogNo      nvarchar(100) NOT NULL,
            CustomerPartNo nvarchar(100) NOT NULL,
            ChangeType     varchar(10)   NOT NULL,   /* SET | REMOVE */
            OverrideAction varchar(5)    NULL,
            Reason         nvarchar(400) NULL,
            ChangedBy      nvarchar(100) NOT NULL,
            ChangedAtUtc   datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_SPCROverrideAudit_At DEFAULT (SYSUTCDATETIME())
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'MES.FVN_SalesPartCrossRefOverrideAudit') AND name = N'IX_MES_FVN_SPCROverrideAudit_Key')
        CREATE INDEX IX_MES_FVN_SPCROverrideAudit_Key ON MES.FVN_SalesPartCrossRefOverrideAudit (SiteCode, CustomerNo, CatalogNo, CustomerPartNo, AuditId);

    /* ---------------------------------------------------------------- 3. Sales Part views */
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartRuntime', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartRuntime;
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartCrossReferenceRuntime', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartCrossReferenceRuntime;
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartCrossReferenceEffective', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartCrossReferenceEffective;
    IF OBJECT_ID(N'MES.vw_FVN_SalesPartEffective', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartEffective;

    EXEC(N'
    CREATE VIEW MES.vw_FVN_SalesPartEffective
    AS
    /* One row per (Site, CatalogNo) known to IFS (current or retired) or to a MES override.
       SourceCode: IFS | IFS_RETIRED (IFS dropped it, no override) | MES_ALLOW | MES_BLOCK.
       A MES-added Sales Part gets conversion factor 1 (1:1 unit); an IFS one keeps its IFS factors. */
    SELECT k.SiteCode, k.CatalogNo,
           CASE WHEN o.OverrideAction = ''ALLOW'' THEN o.InventoryPartNo ELSE p.InventoryPartNo END AS InventoryPartNo,
           p.InventoryPartNo AS IfsInventoryPartNo,
           p.Description, p.SalesUnitMeas, p.PriceUnitMeas,
           CASE WHEN p.CatalogNo IS NOT NULL THEN p.ConvFactor ELSE CONVERT(decimal(24,10), 1) END AS ConvFactor,
           CASE WHEN p.CatalogNo IS NOT NULL THEN p.InvertedConvFactor ELSE CONVERT(decimal(24,10), 1) END AS InvertedConvFactor,
           p.CatalogType,
           CASE WHEN o.OverrideAction = ''ALLOW'' THEN CONVERT(nvarchar(40), N''Y'') ELSE p.ActivePart END AS ActivePart,
           CASE WHEN o.OverrideAction = ''ALLOW'' THEN CONVERT(nvarchar(40), NULL) ELSE p.SalesPartStatus END AS SalesPartStatus,
           p.ActivePart AS IfsActivePart, p.SalesPartStatus AS IfsSalesPartStatus,
           CONVERT(bit, CASE WHEN p.CatalogNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS IfsPresent,
           p.SyncedAtUtc AS IfsSyncedAtUtc,
           o.OverrideAction, o.Reason AS OverrideReason, o.UpdatedBy AS OverrideBy, o.UpdatedAtUtc AS OverrideAtUtc,
           CONVERT(bit, CASE WHEN o.OverrideAction = ''ALLOW'' THEN 1
                             WHEN o.OverrideAction = ''BLOCK'' THEN 0
                             WHEN p.CatalogNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN 1
                             ELSE 0 END) AS IsEffective,
           CONVERT(varchar(12), CASE WHEN o.OverrideAction = ''ALLOW'' THEN ''MES_ALLOW''
                                     WHEN o.OverrideAction = ''BLOCK'' THEN ''MES_BLOCK''
                                     WHEN p.CatalogNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN ''IFS''
                                     ELSE ''IFS_RETIRED'' END) AS SourceCode
    FROM (SELECT SiteCode, CatalogNo FROM IFS.FVN_SalesPart
          UNION
          SELECT SiteCode, CatalogNo FROM MES.FVN_SalesPartOverride) AS k
    LEFT JOIN IFS.FVN_SalesPart AS p ON p.SiteCode = k.SiteCode AND p.CatalogNo = k.CatalogNo
    LEFT JOIN MES.FVN_SalesPartOverride AS o ON o.SiteCode = k.SiteCode AND o.CatalogNo = k.CatalogNo;');

    EXEC(N'
    CREATE VIEW MES.vw_FVN_SalesPartRuntime
    AS
    /* Same columns as IFS.FVN_SalesPart; only rows PC-TP may use. IsPresentInIfs is constant 1 here. */
    SELECT e.SiteCode, e.CatalogNo, e.InventoryPartNo, e.Description, e.SalesUnitMeas, e.PriceUnitMeas,
           e.ConvFactor, e.InvertedConvFactor, e.CatalogType, e.ActivePart, e.SalesPartStatus,
           CONVERT(bit, 1) AS IsPresentInIfs
    FROM MES.vw_FVN_SalesPartEffective AS e
    WHERE e.IsEffective = 1;');

    /* ---------------------------------------------------------------- 4. Cross Reference views */
    EXEC(N'
    CREATE VIEW MES.vw_FVN_SalesPartCrossReferenceEffective
    AS
    /* One row per (Site, Customer, CatalogNo, CustomerPartNo) known to IFS (current or retired) or to a MES override.
       IfsPairPresent = IFS lists the (Customer, CatalogNo) pair with any customer code (needed by FK_FVN_LUU_CrossRef).
       CustomerPartKey = customer code without ''-'' / spaces, upper case (the comparison used by MES.fn_FVN_StockPartCandidates). */
    SELECT k.SiteCode, k.CustomerNo, k.CatalogNo, k.CustomerPartNo,
           UPPER(REPLACE(REPLACE(LTRIM(RTRIM(k.CustomerPartNo)), N''-'', N''''), N'' '', N'''')) AS CustomerPartKey,
           sp.InventoryPartNo,
           x.CustomerUnitMeas,
           CASE WHEN x.CatalogNo IS NOT NULL THEN x.ConvFactor ELSE ISNULL(pr.ConvFactor, CONVERT(decimal(24,10), 1)) END AS ConvFactor,
           CASE WHEN x.CatalogNo IS NOT NULL THEN x.InvertedConvFactor ELSE ISNULL(pr.InvertedConvFactor, CONVERT(decimal(24,10), 1)) END AS InvertedConvFactor,
           x.Description,
           CONVERT(bit, CASE WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS IfsPresent,
           CONVERT(bit, CASE WHEN pr.CatalogNo IS NOT NULL THEN 1 ELSE 0 END) AS IfsPairPresent,
           x.SyncedAtUtc AS IfsSyncedAtUtc,
           o.OverrideAction, o.Reason AS OverrideReason, o.UpdatedBy AS OverrideBy, o.UpdatedAtUtc AS OverrideAtUtc,
           CONVERT(bit, CASE WHEN o.OverrideAction = ''ALLOW'' THEN 1
                             WHEN o.OverrideAction = ''BLOCK'' THEN 0
                             WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN 1
                             ELSE 0 END) AS IsEffective,
           CONVERT(varchar(12), CASE WHEN o.OverrideAction = ''ALLOW'' THEN ''MES_ALLOW''
                                     WHEN o.OverrideAction = ''BLOCK'' THEN ''MES_BLOCK''
                                     WHEN x.CatalogNo IS NOT NULL AND x.IsPresentInIfs = 1 THEN ''IFS''
                                     ELSE ''IFS_RETIRED'' END) AS SourceCode
    FROM (SELECT SiteCode, CustomerNo, CatalogNo, ISNULL(CustomerPartNo, N'''') AS CustomerPartNo FROM IFS.FVN_SalesPartCrossReference
          UNION
          SELECT SiteCode, CustomerNo, CatalogNo, CustomerPartNo FROM MES.FVN_SalesPartCrossRefOverride) AS k
    LEFT JOIN IFS.FVN_SalesPartCrossReference AS x
           ON x.SiteCode = k.SiteCode AND x.CustomerNo = k.CustomerNo AND x.CatalogNo = k.CatalogNo
          AND ISNULL(x.CustomerPartNo, N'''') = k.CustomerPartNo
    LEFT JOIN MES.FVN_SalesPartCrossRefOverride AS o
           ON o.SiteCode = k.SiteCode AND o.CustomerNo = k.CustomerNo AND o.CatalogNo = k.CatalogNo AND o.CustomerPartNo = k.CustomerPartNo
    LEFT JOIN IFS.FVN_SalesPartCrossReference AS pr
           ON pr.SiteCode = k.SiteCode AND pr.CustomerNo = k.CustomerNo AND pr.CatalogNo = k.CatalogNo AND pr.IsPresentInIfs = 1
    LEFT JOIN MES.vw_FVN_SalesPartEffective AS sp
           ON sp.SiteCode = k.SiteCode AND sp.CatalogNo = k.CatalogNo;');

    EXEC(N'
    CREATE VIEW MES.vw_FVN_SalesPartCrossReferenceRuntime
    AS
    /* Same columns as IFS.FVN_SalesPartCrossReference that the delivery check uses; only rows PC-TP may use. */
    SELECT e.SiteCode, e.CustomerNo, e.CatalogNo, e.CustomerPartNo, e.CustomerUnitMeas,
           e.ConvFactor, e.InvertedConvFactor, e.Description, CONVERT(bit, 1) AS IsPresentInIfs
    FROM MES.vw_FVN_SalesPartCrossReferenceEffective AS e
    WHERE e.IsEffective = 1;');

    /* ---------------------------------------------------------------- 5. write procedures: Sales Part */
    IF OBJECT_ID(N'MES.usp_FVN_SalesPartOverride_Set', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_SalesPartOverride_Set;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_SalesPartOverride_Set
        @SiteCode nvarchar(30), @CatalogNo nvarchar(100), @OverrideAction varchar(5),
        @InventoryPartNo nvarchar(100), @Reason nvarchar(400), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @CatalogNo = LTRIM(RTRIM(@CatalogNo));
        SET @InventoryPartNo = NULLIF(LTRIM(RTRIM(@InventoryPartNo)), N''''); SET @Reason = LTRIM(RTRIM(@Reason)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF @OverrideAction NOT IN (''ALLOW'', ''BLOCK'') THROW 59330, ''OverrideAction must be ALLOW or BLOCK.'', 1;
        IF ISNULL(@SiteCode, N'''') = N'''' OR ISNULL(@CatalogNo, N'''') = N'''' THROW 59331, ''Site and CatalogNo are required.'', 1;
        IF ISNULL(@Reason, N'''') = N'''' THROW 59332, ''A reason is required for a MES override.'', 1;
        IF ISNULL(@Actor, N'''') = N'''' THROW 59333, ''Actor is required.'', 1;

        DECLARE @IfsInv nvarchar(100), @IfsPresent bit = 0, @IfsActive nvarchar(40), @IfsStatus nvarchar(40);
        SELECT @IfsInv = InventoryPartNo, @IfsPresent = IsPresentInIfs, @IfsActive = ActivePart, @IfsStatus = SalesPartStatus
        FROM IFS.FVN_SalesPart WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo;

        IF @OverrideAction = ''ALLOW''
        BEGIN
            IF @InventoryPartNo IS NULL THROW 59334, ''ALLOW needs the factory (Inventory) part for this Sales Part.'', 1;
            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode = @SiteCode AND PartNo = @InventoryPartNo)
                THROW 59335, ''Inventory part is not an IFS inventory part of this Site.'', 1;
            IF @IfsPresent = 1 AND @IfsInv = @InventoryPartNo
               AND UPPER(LTRIM(RTRIM(ISNULL(@IfsActive, N'''')))) IN (N''Y'', N''YES'', N''1'', N''TRUE'', N''ACTIVE'')
               AND UPPER(LTRIM(RTRIM(ISNULL(@IfsStatus, N'''')))) NOT IN (N''N'', N''NO'', N''0'', N''FALSE'', N''INACTIVE'', N''OBSOLETE'', N''BLOCKED'', N''CLOSED'')
                THROW 59336, ''IFS already gives this Sales Part the same factory part and it is active; an ALLOW override is not needed.'', 1;
        END
        ELSE
        BEGIN
            SET @InventoryPartNo = NULL;
            IF @IfsPresent = 0 THROW 59337, ''IFS does not list this Sales Part; there is nothing to block.'', 1;
        END;

        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE MES.FVN_SalesPartOverride
               SET OverrideAction = @OverrideAction, InventoryPartNo = @InventoryPartNo, Reason = @Reason,
                   UpdatedBy = @Actor, UpdatedAtUtc = SYSUTCDATETIME()
             WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo;
            IF @@ROWCOUNT = 0
                INSERT MES.FVN_SalesPartOverride(SiteCode, CatalogNo, OverrideAction, InventoryPartNo, Reason, CreatedBy, UpdatedBy)
                VALUES (@SiteCode, @CatalogNo, @OverrideAction, @InventoryPartNo, @Reason, @Actor, @Actor);
            INSERT MES.FVN_SalesPartOverrideAudit(SiteCode, CatalogNo, ChangeType, OverrideAction, InventoryPartNo, Reason, ChangedBy)
            VALUES (@SiteCode, @CatalogNo, ''SET'', @OverrideAction, @InventoryPartNo, @Reason, @Actor);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    IF OBJECT_ID(N'MES.usp_FVN_SalesPartOverride_Remove', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_SalesPartOverride_Remove;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_SalesPartOverride_Remove
        @SiteCode nvarchar(30), @CatalogNo nvarchar(100), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @CatalogNo = LTRIM(RTRIM(@CatalogNo)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF ISNULL(@Actor, N'''') = N'''' THROW 59333, ''Actor is required.'', 1;
        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @Removed TABLE (OverrideAction varchar(5), InventoryPartNo nvarchar(100), Reason nvarchar(400));
            DELETE MES.FVN_SalesPartOverride
            OUTPUT deleted.OverrideAction, deleted.InventoryPartNo, deleted.Reason INTO @Removed
            WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo;
            IF NOT EXISTS (SELECT 1 FROM @Removed) THROW 59338, ''There is no MES override for this Sales Part.'', 1;
            INSERT MES.FVN_SalesPartOverrideAudit(SiteCode, CatalogNo, ChangeType, OverrideAction, InventoryPartNo, Reason, ChangedBy)
            SELECT @SiteCode, @CatalogNo, ''REMOVE'', OverrideAction, InventoryPartNo, Reason, @Actor FROM @Removed;
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* ---------------------------------------------------------------- 6. write procedures: Cross Reference */
    IF OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Set', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Set;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Set
        @SiteCode nvarchar(30), @CustomerNo nvarchar(30), @CatalogNo nvarchar(100), @CustomerPartNo nvarchar(100),
        @OverrideAction varchar(5), @Reason nvarchar(400), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @CustomerNo = LTRIM(RTRIM(@CustomerNo)); SET @CatalogNo = LTRIM(RTRIM(@CatalogNo));
        SET @CustomerPartNo = LTRIM(RTRIM(@CustomerPartNo)); SET @Reason = LTRIM(RTRIM(@Reason)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF @OverrideAction NOT IN (''ALLOW'', ''BLOCK'') THROW 59340, ''OverrideAction must be ALLOW or BLOCK.'', 1;
        IF ISNULL(@SiteCode, N'''') = N'''' OR ISNULL(@CustomerNo, N'''') = N'''' OR ISNULL(@CatalogNo, N'''') = N'''' OR ISNULL(@CustomerPartNo, N'''') = N''''
            THROW 59341, ''Site, customer, CatalogNo and customer part are required.'', 1;
        IF ISNULL(@Reason, N'''') = N'''' THROW 59342, ''A reason is required for a MES override.'', 1;
        IF ISNULL(@Actor, N'''') = N'''' THROW 59343, ''Actor is required.'', 1;

        DECLARE @Key nvarchar(100) = UPPER(REPLACE(REPLACE(@CustomerPartNo, N''-'', N''''), N'' '', N''''));
        DECLARE @IfsExact bit = CASE WHEN EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference
            WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND IsPresentInIfs = 1
              AND ISNULL(CustomerPartNo, N'''') = @CustomerPartNo) THEN 1 ELSE 0 END;

        IF @OverrideAction = ''ALLOW''
        BEGIN
            IF OBJECT_ID(N''IFS.FVN_Customer'', N''U'') IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo = @CustomerNo)
                THROW 59344, ''Customer is not an IFS customer.'', 1;
            IF NOT EXISTS (SELECT 1 FROM MES.vw_FVN_SalesPartRuntime WHERE SiteCode = @SiteCode AND CatalogNo = @CatalogNo)
                THROW 59345, ''The Sales Part is not usable in PC-TP (missing, blocked or retired). Fix the Sales Part first.'', 1;
            IF @IfsExact = 1
                THROW 59346, ''IFS already lists this customer code for the Sales Part; an ALLOW override is not needed.'', 1;
            IF EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference
                       WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND IsPresentInIfs = 1
                         AND CatalogNo <> @CatalogNo
                         AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(CustomerPartNo)), N''-'', N''''), N'' '', N'''')) = @Key)
                THROW 59347, ''IFS maps the same customer code (ignoring - and spaces) to a different Sales Part for this customer; block that row first or use another code.'', 1;
        END
        ELSE
        BEGIN
            IF @IfsExact = 0 THROW 59348, ''IFS does not list this customer code for the Sales Part; there is nothing to block.'', 1;
        END;

        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE MES.FVN_SalesPartCrossRefOverride
               SET OverrideAction = @OverrideAction, Reason = @Reason, UpdatedBy = @Actor, UpdatedAtUtc = SYSUTCDATETIME()
             WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND CustomerPartNo = @CustomerPartNo;
            IF @@ROWCOUNT = 0
                INSERT MES.FVN_SalesPartCrossRefOverride(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, OverrideAction, Reason, CreatedBy, UpdatedBy)
                VALUES (@SiteCode, @CustomerNo, @CatalogNo, @CustomerPartNo, @OverrideAction, @Reason, @Actor, @Actor);
            INSERT MES.FVN_SalesPartCrossRefOverrideAudit(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, ChangeType, OverrideAction, Reason, ChangedBy)
            VALUES (@SiteCode, @CustomerNo, @CatalogNo, @CustomerPartNo, ''SET'', @OverrideAction, @Reason, @Actor);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    IF OBJECT_ID(N'MES.usp_FVN_SalesPartCrossRefOverride_Remove', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Remove;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_SalesPartCrossRefOverride_Remove
        @SiteCode nvarchar(30), @CustomerNo nvarchar(30), @CatalogNo nvarchar(100), @CustomerPartNo nvarchar(100), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @CustomerNo = LTRIM(RTRIM(@CustomerNo)); SET @CatalogNo = LTRIM(RTRIM(@CatalogNo));
        SET @CustomerPartNo = LTRIM(RTRIM(@CustomerPartNo)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF ISNULL(@Actor, N'''') = N'''' THROW 59343, ''Actor is required.'', 1;
        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @Removed TABLE (OverrideAction varchar(5), Reason nvarchar(400));
            DELETE MES.FVN_SalesPartCrossRefOverride
            OUTPUT deleted.OverrideAction, deleted.Reason INTO @Removed
            WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo AND CatalogNo = @CatalogNo AND CustomerPartNo = @CustomerPartNo;
            IF NOT EXISTS (SELECT 1 FROM @Removed) THROW 59349, ''There is no MES override for this customer code.'', 1;
            INSERT MES.FVN_SalesPartCrossRefOverrideAudit(SiteCode, CustomerNo, CatalogNo, CustomerPartNo, ChangeType, OverrideAction, Reason, ChangedBy)
            SELECT @SiteCode, @CustomerNo, @CatalogNo, @CustomerPartNo, ''REMOVE'', OverrideAction, Reason, @Actor FROM @Removed;
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* ---------------------------------------------------------------- 7. delivery gate reads the runtime views */
    DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.fn_FVN_StockPartCandidates', N'IF'));
    IF @Def IS NULL THROW 59350, 'Cannot read MES.fn_FVN_StockPartCandidates.', 1;

    IF CHARINDEX(N'MES.vw_FVN_SalesPartCrossReferenceRuntime', @Def) = 0
    BEGIN
        IF CHARINDEX(N'IFS.FVN_SalesPartCrossReference AS xr', @Def) = 0 OR CHARINDEX(N'IFS.FVN_SalesPart AS sp', @Def) = 0
            THROW 59351, 'Cannot locate the Sales Part / Cross Reference tables in MES.fn_FVN_StockPartCandidates; inspect it manually.', 1;
        SET @Def = REPLACE(@Def, N'IFS.FVN_SalesPartCrossReference AS xr', N'MES.vw_FVN_SalesPartCrossReferenceRuntime AS xr');
        SET @Def = REPLACE(@Def, N'IFS.FVN_SalesPart AS sp', N'MES.vw_FVN_SalesPartRuntime AS sp');
        IF CHARINDEX(N'IFS.FVN_SalesPart', @Def) > 0
            THROW 59352, 'MES.fn_FVN_StockPartCandidates still reads an IFS Sales Part table after patching; inspect it manually.', 1;

        DECLARE @FnPos int = PATINDEX(N'%FUNCTION%', @Def COLLATE Latin1_General_100_CI_AS);
        DECLARE @Header nvarchar(50) = CASE WHEN @FnPos > 1
            THEN UPPER(REPLACE(REPLACE(REPLACE(REPLACE(LEFT(@Def, @FnPos - 1), CHAR(13), N''), CHAR(10), N''), CHAR(9), N''), N' ', N'')) END;
        IF @Header IS NULL OR @Header NOT IN (N'CREATE', N'ALTER', N'CREATEORALTER')
            THROW 59353, 'MES.fn_FVN_StockPartCandidates: cannot recognise the function header.', 1;
        SET @Def = STUFF(@Def, 1, @FnPos - 1, N'ALTER ');
        EXEC sys.sp_executesql @Def;
    END;

    DECLARE @Live nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.fn_FVN_StockPartCandidates', N'IF'));
    IF CHARINDEX(N'MES.vw_FVN_SalesPartCrossReferenceRuntime', @Live) = 0 OR CHARINDEX(N'MES.vw_FVN_SalesPartRuntime', @Live) = 0
       OR CHARINDEX(N'IFS.FVN_SalesPart', @Live) > 0
        THROW 59354, 'MES.fn_FVN_StockPartCandidates was not switched to the runtime views.', 1;

    /* ---------------------------------------------------------------- 8. function permission */
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.SALES_PART_OVERRIDE')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('MES.SALES_PART_OVERRIDE', 'MES', N'Mã bán / Mã khách IFS - điều chỉnh tại PC-TP', 'MES.IFS_MAP_CENTER', 87, 1);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, 'MES.SALES_PART_OVERRIDE', a.ActionCode, 1
    FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
                      WHERE p.RoleId = r.RoleId AND p.FunctionCode = 'MES.SALES_PART_OVERRIDE' AND p.ActionCode = a.ActionCode);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, 'MES.SALES_PART_OVERRIDE', p.ActionCode, p.IsAllowed
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode = 'MES.IFS_MAP_CENTER' AND p.ActionCode = 'VIEW'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                      WHERE x.RoleId = p.RoleId AND x.FunctionCode = 'MES.SALES_PART_OVERRIDE' AND x.ActionCode = p.ActionCode);

    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.RoleId, 'MES.SALES_PART_OVERRIDE', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.RoleDataScope s
    WHERE s.FunctionCode = 'MES.IFS_MAP_CENTER'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope x
                      WHERE x.RoleId = s.RoleId AND x.FunctionCode = 'MES.SALES_PART_OVERRIDE'
                        AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.UserId, 'MES.SALES_PART_OVERRIDE', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.UserDataScope s
    WHERE s.FunctionCode = 'MES.IFS_MAP_CENTER'
      AND NOT EXISTS (SELECT 1 FROM SEC.UserDataScope x
                      WHERE x.UserId = s.UserId AND x.FunctionCode = 'MES.SALES_PART_OVERRIDE'
                        AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('177', N'MES override layer for IFS Sales Part and Sales Part Cross Reference (effective views, audit, delivery gate, permission)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '177';
GO
