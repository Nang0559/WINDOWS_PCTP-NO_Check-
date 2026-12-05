/*
 Migration 175: MES-side management of "Production Line by Part" (PC-TP only, never written back to IFS).

 IFS.FVN_ProductionLinePart (migration 173) stays a read-only mirror of IFS. This migration adds a MES layer on top of it:

 1. MES.FVN_ProductionLinePartOverride       one row per (SiteCode, ProductionLineCode, PartNo) the planner changed in PC-TP.
      ALLOW = the part may be produced on the line even though IFS does not list it (or IFS retired it).
      BLOCK = the part may NOT be produced on the line in PC-TP even though IFS lists it.
      Removing the override returns the pair to what IFS says. Sync never touches this table.
 2. MES.FVN_ProductionLinePartOverrideAudit  who set / removed what, when and why (append only).
 3. MES.vw_FVN_ProductionLinePartEffective   IFS mirror + overrides: IsEffective is THE answer to "may this part be produced on this line".
 4. MES.usp_FVN_ProductionLinePartOverride_Set / _Remove   validated writes (SQL is the final gate, audit in the same transaction).
 5. MES.usp_FVN_ProductionPlan_ImportRow     the 173 gate now reads the effective view (fail closed: a line with no effective part is refused).
 6. MES.vw_FVN_ProductionLinePartStatus / MapHub  counts now use effective parts (map hub columns unchanged).
 7. SEC function MES.PRODUCTION_LINE_PART    VIEW / CREATE, scope SITE; carried forward from MES.PRODUCTION_LINE_SETUP.

 Apply after 173 and 174, in FVN_PCTP. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59240, 'Migration 175 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59241, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '173')
    THROW 59242, 'Migration 173 (IFS production line part sync) must be applied before 175.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '174')
    THROW 59243, 'Migration 174 (production line part map hub) must be applied before 175.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
    THROW 59244, 'RBAC objects are missing. Apply security migrations first.', 1;
IF OBJECT_ID(N'IFS.FVN_ProductionLinePart', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_ProductionLine', N'U') IS NULL
    THROW 59245, 'IFS.FVN_ProductionLinePart / IFS.FVN_ProductionLine is missing (migrations 067, 173).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '175')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. override table */
    IF OBJECT_ID(N'MES.FVN_ProductionLinePartOverride', N'U') IS NULL
        CREATE TABLE MES.FVN_ProductionLinePartOverride
        (
            SiteCode           nvarchar(30)  NOT NULL,
            ProductionLineCode nvarchar(30)  NOT NULL,
            PartNo             nvarchar(100) NOT NULL,
            OverrideAction     varchar(5)    NOT NULL,
            Reason             nvarchar(400) NOT NULL,
            CreatedBy          nvarchar(100) NOT NULL,
            CreatedAtUtc       datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_PLPOverride_Created DEFAULT (SYSUTCDATETIME()),
            UpdatedBy          nvarchar(100) NOT NULL,
            UpdatedAtUtc       datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_PLPOverride_Updated DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_MES_FVN_ProductionLinePartOverride PRIMARY KEY (SiteCode, ProductionLineCode, PartNo),
            CONSTRAINT CK_MES_FVN_ProductionLinePartOverride_Action CHECK (OverrideAction IN ('ALLOW', 'BLOCK')),
            CONSTRAINT CK_MES_FVN_ProductionLinePartOverride_Reason CHECK (LEN(LTRIM(RTRIM(Reason))) > 0)
        );

    /* ---------------------------------------------------------------- 2. audit table */
    IF OBJECT_ID(N'MES.FVN_ProductionLinePartOverrideAudit', N'U') IS NULL
        CREATE TABLE MES.FVN_ProductionLinePartOverrideAudit
        (
            AuditId            bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_MES_FVN_ProductionLinePartOverrideAudit PRIMARY KEY,
            SiteCode           nvarchar(30)  NOT NULL,
            ProductionLineCode nvarchar(30)  NOT NULL,
            PartNo             nvarchar(100) NOT NULL,
            ChangeType         varchar(10)   NOT NULL,   /* SET | REMOVE */
            OverrideAction     varchar(5)    NULL,       /* value after SET; value removed on REMOVE */
            Reason             nvarchar(400) NULL,
            ChangedBy          nvarchar(100) NOT NULL,
            ChangedAtUtc       datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_PLPOverrideAudit_At DEFAULT (SYSUTCDATETIME())
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'MES.FVN_ProductionLinePartOverrideAudit') AND name = N'IX_MES_FVN_PLPOverrideAudit_Key')
        CREATE INDEX IX_MES_FVN_PLPOverrideAudit_Key ON MES.FVN_ProductionLinePartOverrideAudit (SiteCode, ProductionLineCode, PartNo, AuditId);

    /* ---------------------------------------------------------------- 3. effective view */
    IF OBJECT_ID(N'MES.vw_FVN_ProductionLinePartEffective', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionLinePartEffective;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_ProductionLinePartEffective
    AS
    /* One row per (Site, Line, Part) known to IFS (current or retired) or to a MES override.
       SourceCode: IFS (IFS lists it, no override) | IFS_RETIRED (IFS dropped it, no override) |
                   MES_ALLOW (MES override allows) | MES_BLOCK (MES override blocks). */
    SELECT k.SiteCode, k.ProductionLineCode, k.PartNo,
           CONVERT(bit, CASE WHEN p.PartNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS IfsPresent,
           p.SyncedAtUtc AS IfsSyncedAtUtc,
           o.OverrideAction, o.Reason AS OverrideReason, o.UpdatedBy AS OverrideBy, o.UpdatedAtUtc AS OverrideAtUtc,
           CONVERT(bit, CASE WHEN o.OverrideAction = ''ALLOW'' THEN 1
                             WHEN o.OverrideAction = ''BLOCK'' THEN 0
                             WHEN p.PartNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN 1
                             ELSE 0 END) AS IsEffective,
           CONVERT(varchar(12), CASE WHEN o.OverrideAction = ''ALLOW'' THEN ''MES_ALLOW''
                                     WHEN o.OverrideAction = ''BLOCK'' THEN ''MES_BLOCK''
                                     WHEN p.PartNo IS NOT NULL AND p.IsPresentInIfs = 1 THEN ''IFS''
                                     ELSE ''IFS_RETIRED'' END) AS SourceCode
    FROM (SELECT SiteCode, ProductionLineCode, PartNo FROM IFS.FVN_ProductionLinePart
          UNION
          SELECT SiteCode, ProductionLineCode, PartNo FROM MES.FVN_ProductionLinePartOverride) AS k
    LEFT JOIN IFS.FVN_ProductionLinePart AS p
           ON p.SiteCode = k.SiteCode AND p.ProductionLineCode = k.ProductionLineCode AND p.PartNo = k.PartNo
    LEFT JOIN MES.FVN_ProductionLinePartOverride AS o
           ON o.SiteCode = k.SiteCode AND o.ProductionLineCode = k.ProductionLineCode AND o.PartNo = k.PartNo;');

    /* ---------------------------------------------------------------- 4. write procedures */
    IF OBJECT_ID(N'MES.usp_FVN_ProductionLinePartOverride_Set', N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionLinePartOverride_Set;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_ProductionLinePartOverride_Set
        @SiteCode nvarchar(30), @ProductionLineCode nvarchar(30), @PartNo nvarchar(100),
        @OverrideAction varchar(5), @Reason nvarchar(400), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @ProductionLineCode = LTRIM(RTRIM(@ProductionLineCode));
        SET @PartNo = LTRIM(RTRIM(@PartNo)); SET @Reason = LTRIM(RTRIM(@Reason)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF @OverrideAction NOT IN (''ALLOW'', ''BLOCK'') THROW 59250, ''OverrideAction must be ALLOW or BLOCK.'', 1;
        IF ISNULL(@SiteCode, N'''') = N'''' OR ISNULL(@ProductionLineCode, N'''') = N'''' OR ISNULL(@PartNo, N'''') = N''''
            THROW 59251, ''Site, production line and part are required.'', 1;
        IF ISNULL(@Reason, N'''') = N'''' THROW 59252, ''A reason is required for a MES override.'', 1;
        IF ISNULL(@Actor, N'''') = N'''' THROW 59253, ''Actor is required.'', 1;
        IF NOT EXISTS (SELECT 1 FROM IFS.FVN_ProductionLine WHERE SiteCode = @SiteCode AND ProductionLineCode = @ProductionLineCode AND IsActive = 1)
            THROW 59254, ''Production line is not an active IFS line of this Site.'', 1;
        IF NOT EXISTS (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode = @SiteCode AND PartNo = @PartNo)
            THROW 59255, ''Part is not an IFS inventory part of this Site.'', 1;

        DECLARE @IfsPresent bit = CASE WHEN EXISTS (SELECT 1 FROM IFS.FVN_ProductionLinePart
            WHERE SiteCode = @SiteCode AND ProductionLineCode = @ProductionLineCode AND PartNo = @PartNo AND IsPresentInIfs = 1) THEN 1 ELSE 0 END;
        IF @OverrideAction = ''ALLOW'' AND @IfsPresent = 1
            THROW 59256, ''IFS already assigns this part to the line; an ALLOW override is not needed.'', 1;
        IF @OverrideAction = ''BLOCK'' AND @IfsPresent = 0
            THROW 59257, ''IFS does not assign this part to the line; there is nothing to block.'', 1;

        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE MES.FVN_ProductionLinePartOverride
               SET OverrideAction = @OverrideAction, Reason = @Reason, UpdatedBy = @Actor, UpdatedAtUtc = SYSUTCDATETIME()
             WHERE SiteCode = @SiteCode AND ProductionLineCode = @ProductionLineCode AND PartNo = @PartNo;
            IF @@ROWCOUNT = 0
                INSERT MES.FVN_ProductionLinePartOverride(SiteCode, ProductionLineCode, PartNo, OverrideAction, Reason, CreatedBy, UpdatedBy)
                VALUES (@SiteCode, @ProductionLineCode, @PartNo, @OverrideAction, @Reason, @Actor, @Actor);
            INSERT MES.FVN_ProductionLinePartOverrideAudit(SiteCode, ProductionLineCode, PartNo, ChangeType, OverrideAction, Reason, ChangedBy)
            VALUES (@SiteCode, @ProductionLineCode, @PartNo, ''SET'', @OverrideAction, @Reason, @Actor);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    IF OBJECT_ID(N'MES.usp_FVN_ProductionLinePartOverride_Remove', N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionLinePartOverride_Remove;
    EXEC(N'
    CREATE PROCEDURE MES.usp_FVN_ProductionLinePartOverride_Remove
        @SiteCode nvarchar(30), @ProductionLineCode nvarchar(30), @PartNo nvarchar(100), @Actor nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @ProductionLineCode = LTRIM(RTRIM(@ProductionLineCode));
        SET @PartNo = LTRIM(RTRIM(@PartNo)); SET @Actor = LTRIM(RTRIM(@Actor));
        IF ISNULL(@Actor, N'''') = N'''' THROW 59253, ''Actor is required.'', 1;
        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @Removed TABLE (OverrideAction varchar(5), Reason nvarchar(400));
            DELETE MES.FVN_ProductionLinePartOverride
            OUTPUT deleted.OverrideAction, deleted.Reason INTO @Removed
            WHERE SiteCode = @SiteCode AND ProductionLineCode = @ProductionLineCode AND PartNo = @PartNo;
            IF NOT EXISTS (SELECT 1 FROM @Removed) THROW 59258, ''There is no MES override for this line / part.'', 1;
            INSERT MES.FVN_ProductionLinePartOverrideAudit(SiteCode, ProductionLineCode, PartNo, ChangeType, OverrideAction, Reason, ChangedBy)
            SELECT @SiteCode, @ProductionLineCode, @PartNo, ''REMOVE'', OverrideAction, Reason, @Actor FROM @Removed;
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* ---------------------------------------------------------------- 5. plan import gate reads the effective view */
    DECLARE @Def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow', N'P'));
    IF @Def IS NULL THROW 59260, 'Cannot read MES.usp_FVN_ProductionPlan_ImportRow.', 1;

    DECLARE @OldList nvarchar(400) =
        N'FROM IFS.FVN_ProductionLinePart WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND IsPresentInIfs=1)';
    DECLARE @NewList nvarchar(400) =
        N'FROM MES.vw_FVN_ProductionLinePartEffective WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND IsEffective=1)';
    DECLARE @OldPart nvarchar(400) =
        N'FROM IFS.FVN_ProductionLinePart WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND PartNo=@ProductPartNo AND IsPresentInIfs=1)';
    DECLARE @NewPart nvarchar(400) =
        N'FROM MES.vw_FVN_ProductionLinePartEffective WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND PartNo=@ProductPartNo AND IsEffective=1)';

    IF CHARINDEX(N'MES.vw_FVN_ProductionLinePartEffective', @Def) = 0
    BEGIN
        IF CHARINDEX(@OldList, @Def) = 0 OR CHARINDEX(@OldPart, @Def) = 0
            THROW 59261, 'Cannot locate the migration 173 production line part gate in the plan import procedure; inspect it manually.', 1;
        SET @Def = REPLACE(@Def, @OldList, @NewList);
        SET @Def = REPLACE(@Def, @OldPart, @NewPart);
        SET @Def = REPLACE(@Def, N'is not assigned to this production line in IFS (Production Line by Part).',
                                 N'is not assigned to this production line (IFS Production Line by Part, after MES overrides).');
    END;

    DECLARE @ProcPos int = PATINDEX(N'%PROC%', @Def COLLATE Latin1_General_100_CI_AS);
    DECLARE @HeaderPrefix nvarchar(50) = CASE WHEN @ProcPos > 1
        THEN UPPER(REPLACE(REPLACE(REPLACE(REPLACE(LEFT(@Def, @ProcPos - 1), CHAR(13), N''), CHAR(10), N''), CHAR(9), N''), N' ', N'')) END;
    IF @HeaderPrefix IS NULL OR @HeaderPrefix NOT IN (N'CREATE', N'ALTER', N'CREATEORALTER')
        THROW 59262, 'MES.usp_FVN_ProductionPlan_ImportRow: cannot recognise the procedure header.', 1;
    SET @Def = STUFF(@Def, 1, @ProcPos - 1, N'ALTER ');
    EXEC sys.sp_executesql @Def;

    DECLARE @Live nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow', N'P'));
    IF CHARINDEX(N'MES.vw_FVN_ProductionLinePartEffective', @Live) = 0 OR CHARINDEX(N'IFS.FVN_ProductionLinePart', @Live) > 0
        THROW 59263, 'Plan import procedure was not switched to the effective production line part view.', 1;

    /* ---------------------------------------------------------------- 6. status and hub views use effective parts */
    IF OBJECT_ID(N'MES.vw_FVN_ProductionLinePartStatus', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionLinePartStatus;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_ProductionLinePartStatus
    AS
    /* PartCount = effective parts (IFS after MES overrides). 0 means the plan upload is refused for that line. */
    SELECT l.SiteCode, l.ProductionLineCode, l.Description,
           (SELECT COUNT(*) FROM MES.vw_FVN_ProductionLinePartEffective e
             WHERE e.SiteCode = l.SiteCode AND e.ProductionLineCode = l.ProductionLineCode AND e.IsEffective = 1) AS PartCount,
           CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ProductionLotCodeMap m
                                           WHERE m.SiteCode = l.SiteCode AND m.PlanProductionLineCode = l.ProductionLineCode AND m.IsActive = 1)
                             THEN 1 ELSE 0 END) AS HasActiveLotMap,
           l.IsActive AS LineIsActive
    FROM IFS.FVN_ProductionLine AS l;');

    IF OBJECT_ID(N'MES.vw_FVN_ProductionLinePartMapHub', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionLinePartMapHub;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_ProductionLinePartMapHub
    AS
    SELECT m.SiteCode,
           CONVERT(nvarchar(40), N''PRODUCTION_LINE_PART'') AS StageCode,
           CONVERT(int, 12) AS StageOrder,
           CONVERT(int, COUNT(*)) AS TotalCount,
           CONVERT(int, SUM(CASE WHEN p.PartCount > 0 THEN 1 ELSE 0 END)) AS MappedCount,
           CONVERT(int, SUM(CASE WHEN p.PartCount = 0 THEN 1 ELSE 0 END)) AS PendingCount,
           MAX(p.LastSyncUtc) AS LastSyncUtc
    FROM MES.FVN_ProductionLotCodeMap AS m
    JOIN IFS.FVN_ProductionLine AS l
      ON l.SiteCode = m.SiteCode AND l.ProductionLineCode = m.PlanProductionLineCode AND l.IsActive = 1
    OUTER APPLY (SELECT COUNT(*) AS PartCount, MAX(x.IfsSyncedAtUtc) AS LastSyncUtc
                 FROM MES.vw_FVN_ProductionLinePartEffective AS x
                 WHERE x.SiteCode = m.SiteCode AND x.ProductionLineCode = m.PlanProductionLineCode AND x.IsEffective = 1) AS p
    WHERE m.IsActive = 1
    GROUP BY m.SiteCode;');

    /* ---------------------------------------------------------------- 7. function permission */
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.PRODUCTION_LINE_PART')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('MES.PRODUCTION_LINE_PART', 'MES', N'Mã hàng theo chuyền (Production Line by Part)', 'MES.PLAN_UPLOAD', 66, 1);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, 'MES.PRODUCTION_LINE_PART', a.ActionCode, 1
    FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a
    WHERE r.RoleCode = 'SYSTEM_ADMIN'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
                      WHERE p.RoleId = r.RoleId AND p.FunctionCode = 'MES.PRODUCTION_LINE_PART' AND p.ActionCode = a.ActionCode);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, 'MES.PRODUCTION_LINE_PART', p.ActionCode, p.IsAllowed
    FROM SEC.RoleFunctionPermission p
    WHERE p.FunctionCode = 'MES.PRODUCTION_LINE_SETUP' AND p.ActionCode IN ('VIEW', 'CREATE')
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                      WHERE x.RoleId = p.RoleId AND x.FunctionCode = 'MES.PRODUCTION_LINE_PART' AND x.ActionCode = p.ActionCode);

    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.RoleId, 'MES.PRODUCTION_LINE_PART', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.RoleDataScope s
    WHERE s.FunctionCode = 'MES.PRODUCTION_LINE_SETUP'
      AND NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope x
                      WHERE x.RoleId = s.RoleId AND x.FunctionCode = 'MES.PRODUCTION_LINE_PART'
                        AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.UserId, 'MES.PRODUCTION_LINE_PART', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
    FROM SEC.UserDataScope s
    WHERE s.FunctionCode = 'MES.PRODUCTION_LINE_SETUP'
      AND NOT EXISTS (SELECT 1 FROM SEC.UserDataScope x
                      WHERE x.UserId = s.UserId AND x.FunctionCode = 'MES.PRODUCTION_LINE_PART'
                        AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('175', N'MES override layer for IFS Production Line by Part (effective view, audit, permission)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '175';
GO
