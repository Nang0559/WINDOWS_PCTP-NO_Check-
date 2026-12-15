/*
 Migration 178: load Gear and Production Shift definitions from Bravo.

 Bravo                                  PC-TP (FVN_PCTP)
 -------------------------------------  --------------------------------------------------------------
 B20Gear  (Code, Name, IsActive)    ->  dbo.FVN_Gear            (GearCode int, GearName nvarchar(20))      global, not Site scoped
 B20Shift (Code, Name, IsActive)    ->  MES.FVN_ProductionShift (SiteCode, ShiftCode, ShiftName, ...)     Site scoped (migration 033)

 Bravo tree / audit columns (Id, ParentId, IsGroup, BranchCode, Name2, CreatedBy/At, ModifiedBy/At, timestamp) are not copied;
 group rows (IsGroup = 1) are skipped. Same pattern as migration 064 (packing spec): @DryRun = 1 (default) changes nothing and
 only reports; rows that cannot be loaded are listed with a reason instead of failing the whole load.

 Shift: the table already exists (MES.FVN_ProductionShift, 033) and is what the plan upload (usp_FVN_ProductionPlan_ImportRow),
 the LOT scope check (160) and the shift lookups read, so it is NOT replaced by a second table. Bravo B20Shift has no start /
 end time, so StartTime / EndTime become NULLable (both NULL, or both set and different). A shift loaded from Bravo is usable for
 plan upload straight away; the times can be filled in later with usp_FVN_ProductionShift_Save. Existing times are never
 overwritten by the Bravo sync.

 Gear skip reasons:  GEAR_CODE_NOT_INT, NAME_INVALID (empty or > 20 chars), NAME_DUPLICATE_IN_BRAVO, NAME_USED_BY_OTHER_GEAR
 Shift skip reasons: SHIFT_CODE_INVALID (empty or > 20 chars)
 Several Bravo rows with the same Code: the active, most recently modified one wins.

 New SEC functions (VIEW / CREATE):
   MES.PRODUCTION_SHIFT_SETUP   scope SITE   carried forward from MES.PRODUCTION_LINE_SETUP
   MES.GEAR_SETUP               no data scope carried forward from MES.PRODUCTION_LINE_SETUP
 Apply after migration 177. SQL Server 2016 compatible (stub + ALTER; no CREATE OR ALTER).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 55800, 'Migration 178 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '177')
    THROW 55801, 'Migration 177 must be applied before 178.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionShift', N'U') IS NULL
    THROW 55802, 'MES.FVN_ProductionShift is missing: apply migration 033 first.', 1;
IF OBJECT_ID(N'dbo.FVN_Gear', N'U') IS NULL
    THROW 55803, 'dbo.FVN_Gear is missing: apply migration 014 first.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission', N'U') IS NULL
    THROW 55804, 'RBAC objects are missing. Apply security migrations first.', 1;
GO

/* 1) Shift times become optional (Bravo B20Shift does not carry them). Idempotent. */
BEGIN TRY
    BEGIN TRANSACTION;

    IF EXISTS (SELECT 1 FROM sys.check_constraints
                WHERE name = N'CK_FVN_ProductionShift_Time' AND parent_object_id = OBJECT_ID(N'MES.FVN_ProductionShift'))
        ALTER TABLE MES.FVN_ProductionShift DROP CONSTRAINT CK_FVN_ProductionShift_Time;

    IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'MES.FVN_ProductionShift') AND name = N'StartTime' AND is_nullable = 0)
        ALTER TABLE MES.FVN_ProductionShift ALTER COLUMN StartTime time(0) NULL;
    IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'MES.FVN_ProductionShift') AND name = N'EndTime' AND is_nullable = 0)
        ALTER TABLE MES.FVN_ProductionShift ALTER COLUMN EndTime time(0) NULL;

    IF NOT EXISTS (SELECT 1 FROM sys.check_constraints
                    WHERE name = N'CK_FVN_ProductionShift_TimeOptional' AND parent_object_id = OBJECT_ID(N'MES.FVN_ProductionShift'))
        ALTER TABLE MES.FVN_ProductionShift ADD CONSTRAINT CK_FVN_ProductionShift_TimeOptional CHECK
            ((StartTime IS NULL AND EndTime IS NULL)
             OR (StartTime IS NOT NULL AND EndTime IS NOT NULL AND StartTime <> EndTime));

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* 2) SEC functions + carried-forward grants. Idempotent. */
BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.PRODUCTION_SHIFT_SETUP')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('MES.PRODUCTION_SHIFT_SETUP', 'MES', N'Khai báo ca sản xuất theo Site (đồng bộ Bravo B20Shift)', 'MES.PLAN_UPLOAD', 66, 1);
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.GEAR_SETUP')
        INSERT SEC.FunctionCatalog(FunctionCode, ModuleCode, FunctionName, ParentFunctionCode, SortOrder, IsActive)
        VALUES('MES.GEAR_SETUP', 'MES', N'Khai báo Gear dùng chung (đồng bộ Bravo B20Gear)', 'MES.PLAN_UPLOAD', 67, 1);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT r.RoleId, f.FunctionCode, a.ActionCode, 1
      FROM SEC.Role r
     CROSS JOIN SEC.ActionCatalog a
     CROSS JOIN (VALUES ('MES.PRODUCTION_SHIFT_SETUP'), ('MES.GEAR_SETUP')) AS f(FunctionCode)
     WHERE r.RoleCode = 'SYSTEM_ADMIN'
       AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission p
                        WHERE p.RoleId = r.RoleId AND p.FunctionCode = f.FunctionCode AND p.ActionCode = a.ActionCode);

    INSERT SEC.RoleFunctionPermission(RoleId, FunctionCode, ActionCode, IsAllowed)
    SELECT p.RoleId, f.FunctionCode, p.ActionCode, p.IsAllowed
      FROM SEC.RoleFunctionPermission p
     CROSS JOIN (VALUES ('MES.PRODUCTION_SHIFT_SETUP'), ('MES.GEAR_SETUP')) AS f(FunctionCode)
     WHERE p.FunctionCode = 'MES.PRODUCTION_LINE_SETUP' AND p.ActionCode IN ('VIEW', 'CREATE')
       AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission x
                        WHERE x.RoleId = p.RoleId AND x.FunctionCode = f.FunctionCode AND x.ActionCode = p.ActionCode);

    /* Site scopes only for the Site-scoped shift screen. */
    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.RoleId, 'MES.PRODUCTION_SHIFT_SETUP', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
      FROM SEC.RoleDataScope s
     WHERE s.FunctionCode = 'MES.PRODUCTION_LINE_SETUP'
       AND NOT EXISTS (SELECT 1 FROM SEC.RoleDataScope x
                        WHERE x.RoleId = s.RoleId AND x.FunctionCode = 'MES.PRODUCTION_SHIFT_SETUP'
                          AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue
                          AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
    SELECT s.UserId, 'MES.PRODUCTION_SHIFT_SETUP', s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
      FROM SEC.UserDataScope s
     WHERE s.FunctionCode = 'MES.PRODUCTION_LINE_SETUP'
       AND NOT EXISTS (SELECT 1 FROM SEC.UserDataScope x
                        WHERE x.UserId = s.UserId AND x.FunctionCode = 'MES.PRODUCTION_SHIFT_SETUP'
                          AND x.ScopeType = s.ScopeType AND x.ScopeValue = s.ScopeValue
                          AND ISNULL(x.SiteCode, N'') = ISNULL(s.SiteCode, N''));

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* 3) Manual save: Gear */
IF OBJECT_ID(N'MES.usp_FVN_Gear_Save', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Gear_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Gear_Save
    @GearCode  int,
    @GearName  nvarchar(20),
    @IsActive  bit = 1,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @GearName = LTRIM(RTRIM(ISNULL(@GearName, N'')));
    IF @GearCode IS NULL OR @GearCode < 0 THROW 55810, 'GearCode must be a non-negative integer.', 1;
    IF @GearName = N'' THROW 55811, 'GearName is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 55812, 'ActorCode is required.', 1;
    IF EXISTS (SELECT 1 FROM dbo.FVN_Gear WHERE GearName = @GearName AND GearCode <> @GearCode)
        THROW 55813, 'GearName is already used by another GearCode.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS (SELECT 1 FROM dbo.FVN_Gear WITH (UPDLOCK, HOLDLOCK) WHERE GearCode = @GearCode)
            UPDATE dbo.FVN_Gear
               SET GearName = @GearName, IsActive = ISNULL(@IsActive, 1), ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = @ActorCode
             WHERE GearCode = @GearCode;
        ELSE
            INSERT dbo.FVN_Gear (GearCode, GearName, IsActive, CreatedBy)
            VALUES (@GearCode, @GearName, ISNULL(@IsActive, 1), @ActorCode);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* 4) Manual save: Shift */
IF OBJECT_ID(N'MES.usp_FVN_ProductionShift_Save', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionShift_Save AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionShift_Save
    @SiteCode        nvarchar(30),
    @ShiftCode       nvarchar(20),
    @ShiftName       nvarchar(100),
    @StartTime       time(0) = NULL,
    @EndTime         time(0) = NULL,
    @CrossesMidnight bit = 0,
    @IsActive        bit = 1,
    @ActorCode       nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode  = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @ShiftCode = LTRIM(RTRIM(ISNULL(@ShiftCode, N'')));
    SET @ShiftName = LTRIM(RTRIM(ISNULL(@ShiftName, N'')));
    IF @SiteCode = N'' THROW 55820, 'SiteCode is required.', 1;
    IF @ShiftCode = N'' THROW 55821, 'ShiftCode is required.', 1;
    IF @ShiftName = N'' THROW 55822, 'ShiftName is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 55823, 'ActorCode is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 55824, 'Site is not registered or inactive for PCTP.', 1;
    IF (@StartTime IS NULL AND @EndTime IS NOT NULL) OR (@StartTime IS NOT NULL AND @EndTime IS NULL)
        THROW 55825, 'StartTime and EndTime must be both set or both empty.', 1;
    IF @StartTime = @EndTime THROW 55826, 'StartTime and EndTime must differ.', 1;
    IF @StartTime IS NULL SET @CrossesMidnight = 0;
    ELSE IF ISNULL(@CrossesMidnight, 0) <> CASE WHEN @EndTime < @StartTime THEN 1 ELSE 0 END
        THROW 55827, 'CrossesMidnight must be 1 exactly when EndTime is earlier than StartTime.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS (SELECT 1 FROM MES.FVN_ProductionShift WITH (UPDLOCK, HOLDLOCK) WHERE SiteCode = @SiteCode AND ShiftCode = @ShiftCode)
            UPDATE MES.FVN_ProductionShift
               SET ShiftName = @ShiftName, StartTime = @StartTime, EndTime = @EndTime,
                   CrossesMidnight = ISNULL(@CrossesMidnight, 0), IsActive = ISNULL(@IsActive, 1)
             WHERE SiteCode = @SiteCode AND ShiftCode = @ShiftCode;
        ELSE
            INSERT MES.FVN_ProductionShift (SiteCode, ShiftCode, ShiftName, StartTime, EndTime, CrossesMidnight, IsActive)
            VALUES (@SiteCode, @ShiftCode, @ShiftName, @StartTime, @EndTime, ISNULL(@CrossesMidnight, 0), ISNULL(@IsActive, 1));
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* 5) Bravo import: Gear (global) */
IF OBJECT_ID(N'MES.usp_FVN_Gear_ImportBravo', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Gear_ImportBravo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Gear_ImportBravo
    @ActorCode     nvarchar(100),
    @BravoDatabase sysname = N'B7R2_FCC',
    @DryRun        bit = 1
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 55830, 'ActorCode is required.', 1;
    IF @BravoDatabase IS NULL OR NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @BravoDatabase)
        THROW 55831, 'Bravo database was not found on this SQL Server instance.', 1;
    SET @DryRun = ISNULL(@DryRun, 1);

    CREATE TABLE #Src (Code nvarchar(60) NOT NULL, Name nvarchar(200) NULL, IsActive bit NOT NULL);

    DECLARE @sql nvarchar(max) = N'
    ;WITH q AS
    (
        SELECT LTRIM(RTRIM(CONVERT(nvarchar(60), Code)))   AS Code,
               LTRIM(RTRIM(CONVERT(nvarchar(200), ISNULL(NULLIF(LTRIM(RTRIM(Name)), N''''), Name2)))) AS Name,
               CONVERT(bit, ISNULL(IsActive, 1))           AS IsActive,
               ROW_NUMBER() OVER (PARTITION BY LTRIM(RTRIM(CONVERT(nvarchar(60), Code)))
                                  ORDER BY CONVERT(int, ISNULL(IsActive, 1)) DESC,
                                           ISNULL(ModifiedAt, CreatedAt) DESC, Id DESC) AS Rn
          FROM ' + QUOTENAME(@BravoDatabase) + N'.dbo.B20Gear
         WHERE ISNULL(IsGroup, 0) = 0 AND Code IS NOT NULL AND LTRIM(RTRIM(CONVERT(nvarchar(60), Code))) <> N''''
    )
    INSERT #Src (Code, Name, IsActive) SELECT Code, Name, IsActive FROM q WHERE Rn = 1;';
    EXEC sys.sp_executesql @sql;

    CREATE TABLE #Skipped (Code nvarchar(60), Name nvarchar(200), Reason varchar(30));
    CREATE TABLE #Valid (GearCode int NOT NULL PRIMARY KEY, GearName nvarchar(20) NOT NULL, IsActive bit NOT NULL);

    INSERT #Skipped SELECT Code, Name, 'GEAR_CODE_NOT_INT' FROM #Src WHERE TRY_CONVERT(int, Code) IS NULL OR TRY_CONVERT(int, Code) < 0;
    INSERT #Skipped SELECT Code, Name, 'NAME_INVALID' FROM #Src s
     WHERE TRY_CONVERT(int, Code) >= 0 AND (NULLIF(LTRIM(RTRIM(s.Name)), N'') IS NULL OR LEN(s.Name) > 20);

    ;WITH ok AS
    (
        SELECT s.Code, s.Name, s.IsActive, TRY_CONVERT(int, s.Code) AS GearCode
          FROM #Src s
         WHERE TRY_CONVERT(int, s.Code) >= 0 AND NULLIF(LTRIM(RTRIM(s.Name)), N'') IS NOT NULL AND LEN(s.Name) <= 20
    )
    INSERT #Skipped SELECT o.Code, o.Name, 'NAME_DUPLICATE_IN_BRAVO'
      FROM ok o WHERE EXISTS (SELECT 1 FROM ok x WHERE x.Name = o.Name AND x.GearCode <> o.GearCode);

    INSERT #Skipped SELECT s.Code, s.Name, 'NAME_USED_BY_OTHER_GEAR'
      FROM #Src s
     WHERE TRY_CONVERT(int, s.Code) >= 0 AND NULLIF(LTRIM(RTRIM(s.Name)), N'') IS NOT NULL AND LEN(s.Name) <= 20
       AND NOT EXISTS (SELECT 1 FROM #Skipped k WHERE k.Code = s.Code)
       AND EXISTS (SELECT 1 FROM dbo.FVN_Gear g WHERE g.GearName = s.Name AND g.GearCode <> TRY_CONVERT(int, s.Code));

    INSERT #Valid (GearCode, GearName, IsActive)
    SELECT TRY_CONVERT(int, s.Code), s.Name, s.IsActive
      FROM #Src s
     WHERE TRY_CONVERT(int, s.Code) >= 0 AND NULLIF(LTRIM(RTRIM(s.Name)), N'') IS NOT NULL AND LEN(s.Name) <= 20
       AND NOT EXISTS (SELECT 1 FROM #Skipped k WHERE k.Code = s.Code);

    DECLARE @Total int = (SELECT COUNT(*) FROM #Src), @WillInsert int, @WillUpdate int, @Unchanged int,
            @Skipped int = (SELECT COUNT(DISTINCT Code) FROM #Skipped);
    SELECT @WillInsert = COUNT(*) FROM #Valid v WHERE NOT EXISTS (SELECT 1 FROM dbo.FVN_Gear t WHERE t.GearCode = v.GearCode);
    SELECT @WillUpdate = COUNT(*) FROM #Valid v JOIN dbo.FVN_Gear t ON t.GearCode = v.GearCode
     WHERE t.GearName <> v.GearName OR t.IsActive <> v.IsActive;
    SET @Unchanged = (SELECT COUNT(*) FROM #Valid) - @WillInsert - @WillUpdate;

    IF @DryRun = 0
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE t
               SET GearName = v.GearName, IsActive = v.IsActive, ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = @ActorCode
              FROM dbo.FVN_Gear t WITH (UPDLOCK, HOLDLOCK)
              JOIN #Valid v ON v.GearCode = t.GearCode
             WHERE t.GearName <> v.GearName OR t.IsActive <> v.IsActive;
            INSERT dbo.FVN_Gear (GearCode, GearName, IsActive, CreatedBy)
            SELECT v.GearCode, v.GearName, v.IsActive, @ActorCode
              FROM #Valid v WHERE NOT EXISTS (SELECT 1 FROM dbo.FVN_Gear t WITH (UPDLOCK, HOLDLOCK) WHERE t.GearCode = v.GearCode);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;

    SELECT @Total AS TotalRows, @WillInsert AS InsertRows, @WillUpdate AS UpdateRows, @Unchanged AS UnchangedRows,
           @Skipped AS SkippedRows, 0 AS TimesMissing, @DryRun AS DryRun;
    SELECT Code, Name, Reason FROM #Skipped ORDER BY Reason, Code;
END;
GO

/* 6) Bravo import: Shift (one Site) */
IF OBJECT_ID(N'MES.usp_FVN_ProductionShift_ImportBravo', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionShift_ImportBravo AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionShift_ImportBravo
    @SiteCode      nvarchar(30),
    @ActorCode     nvarchar(100),
    @BravoDatabase sysname = N'B7R2_FCC',
    @DryRun        bit = 1
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 55840, 'SiteCode is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 55841, 'ActorCode is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 55842, 'Site is not registered or inactive for PCTP.', 1;
    IF @BravoDatabase IS NULL OR NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @BravoDatabase)
        THROW 55843, 'Bravo database was not found on this SQL Server instance.', 1;
    SET @DryRun = ISNULL(@DryRun, 1);

    CREATE TABLE #Src (Code nvarchar(60) NOT NULL, Name nvarchar(200) NULL, IsActive bit NOT NULL);

    DECLARE @sql nvarchar(max) = N'
    ;WITH q AS
    (
        SELECT LTRIM(RTRIM(CONVERT(nvarchar(60), Code)))   AS Code,
               LTRIM(RTRIM(CONVERT(nvarchar(200), ISNULL(NULLIF(LTRIM(RTRIM(Name)), N''''), Name2)))) AS Name,
               CONVERT(bit, ISNULL(IsActive, 1))           AS IsActive,
               ROW_NUMBER() OVER (PARTITION BY LTRIM(RTRIM(CONVERT(nvarchar(60), Code)))
                                  ORDER BY CONVERT(int, ISNULL(IsActive, 1)) DESC,
                                           ISNULL(ModifiedAt, CreatedAt) DESC, Id DESC) AS Rn
          FROM ' + QUOTENAME(@BravoDatabase) + N'.dbo.B20Shift
         WHERE ISNULL(IsGroup, 0) = 0 AND Code IS NOT NULL AND LTRIM(RTRIM(CONVERT(nvarchar(60), Code))) <> N''''
    )
    INSERT #Src (Code, Name, IsActive) SELECT Code, Name, IsActive FROM q WHERE Rn = 1;';
    EXEC sys.sp_executesql @sql;

    CREATE TABLE #Skipped (Code nvarchar(60), Name nvarchar(200), Reason varchar(30));
    CREATE TABLE #Valid (ShiftCode nvarchar(20) NOT NULL PRIMARY KEY, ShiftName nvarchar(100) NOT NULL, IsActive bit NOT NULL);

    INSERT #Skipped SELECT Code, Name, 'SHIFT_CODE_INVALID' FROM #Src WHERE LEN(Code) > 20;
    /* Shift name falls back to the code when Bravo has no name. */
    INSERT #Valid (ShiftCode, ShiftName, IsActive)
    SELECT s.Code, LEFT(ISNULL(NULLIF(LTRIM(RTRIM(s.Name)), N''), s.Code), 100), s.IsActive
      FROM #Src s WHERE LEN(s.Code) <= 20;

    DECLARE @Total int = (SELECT COUNT(*) FROM #Src), @WillInsert int, @WillUpdate int, @Unchanged int,
            @Skipped int = (SELECT COUNT(*) FROM #Skipped), @TimesMissing int;
    SELECT @WillInsert = COUNT(*) FROM #Valid v
     WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionShift t WHERE t.SiteCode = @SiteCode AND t.ShiftCode = v.ShiftCode);
    SELECT @WillUpdate = COUNT(*) FROM #Valid v
      JOIN MES.FVN_ProductionShift t ON t.SiteCode = @SiteCode AND t.ShiftCode = v.ShiftCode
     WHERE t.ShiftName <> v.ShiftName OR t.IsActive <> v.IsActive;
    SET @Unchanged = (SELECT COUNT(*) FROM #Valid) - @WillInsert - @WillUpdate;

    IF @DryRun = 0
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
            /* Only name / active flag are synchronised; StartTime / EndTime / CrossesMidnight stay as maintained in PC-TP. */
            UPDATE t SET ShiftName = v.ShiftName, IsActive = v.IsActive
              FROM MES.FVN_ProductionShift t WITH (UPDLOCK, HOLDLOCK)
              JOIN #Valid v ON t.SiteCode = @SiteCode AND t.ShiftCode = v.ShiftCode
             WHERE t.ShiftName <> v.ShiftName OR t.IsActive <> v.IsActive;
            INSERT MES.FVN_ProductionShift (SiteCode, ShiftCode, ShiftName, StartTime, EndTime, CrossesMidnight, IsActive)
            SELECT @SiteCode, v.ShiftCode, v.ShiftName, NULL, NULL, 0, v.IsActive
              FROM #Valid v
             WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionShift t WITH (UPDLOCK, HOLDLOCK)
                                WHERE t.SiteCode = @SiteCode AND t.ShiftCode = v.ShiftCode);
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;

    SELECT @TimesMissing = COUNT(*) FROM MES.FVN_ProductionShift
     WHERE SiteCode = @SiteCode AND IsActive = 1 AND (StartTime IS NULL OR EndTime IS NULL);

    SELECT @Total AS TotalRows, @WillInsert AS InsertRows, @WillUpdate AS UpdateRows, @Unchanged AS UnchangedRows,
           @Skipped AS SkippedRows, @TimesMissing AS TimesMissing, @DryRun AS DryRun;
    SELECT Code, Name, Reason FROM #Skipped ORDER BY Reason, Code;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '178')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('178', N'Gear and production shift definitions from Bravo B20Gear / B20Shift');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '178';
GO
