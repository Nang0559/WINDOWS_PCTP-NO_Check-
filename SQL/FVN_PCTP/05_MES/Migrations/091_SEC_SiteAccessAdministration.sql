/*
 Migration 091 (rev 2): Site access is granted where permissions are granted (role / account), once, for every function.

 Principle: every Site has every function (shipping, component warehouse, supplier, customer, production, reports).
 WHAT an account may do comes from function/action permissions; WHERE it may do it comes from its Site grants.
 One account may hold several Sites. A "Site grant" is a FUNCTION-WIDE data-scope row:
     FunctionCode = NULL, ScopeType = 'SITE', ScopeValue = <SiteCode>, SiteCode = NULL, IsAllowed = 1
 A "Site deny" is the same row with IsAllowed = 0 (a deny always wins, from any source).

 Effective Sites of an ACCOUNT = its own function-wide rows  UNION  the function-wide rows of its active roles, minus denies.
 (Application side: UserSession treats an account's function-wide SITE rows as ADDITIVE to its roles, not as a replacement
  of the role policy. Function-specific account rows keep their old meaning: a complete allow-list for that function.)

 Changes against rev 1 (rev 1 was never wired to the application):
   1. File is .sql (rev 1 was .sql.txt and would not be picked up by the migration runner).
   2. REVOKE was a silent no-op when the Site came from an ALL scope (or, for an account, from a role). It now writes an
      explicit function-wide deny row exactly when the Site would otherwise stay granted. New mode INHERIT removes the
      account's / role's own rows for the Site without writing a deny.
   3. GRANT is verified: when another source (a role deny) still blocks the Site the call fails and rolls back instead of
      reporting success.
   4. ListSiteAccess for an account shows the EFFECTIVE result with its source (direct / role / ALL / denied), not only direct rows.
   5. Per-target applock, canonical SiteCode casing, before/after audit JSON, SYSTEM_ADMIN protected in every mode.
   6. Multi-batch script guarded with SET NOEXEC (a THROW in batch 1 does not stop batch 2). Objects are dropped and re-created
      (SQL Server 2016 RTM has no CREATE OR ALTER), so re-running the file upgrades rev 1 objects in place.
   7. Pre-flight result set: accounts whose legacy function-wide SITE rows used to REPLACE their role policy (see section 7).

 Objects: SEC.fn_SiteAccess, SEC.usp_Admin_ListSiteAccess, SEC.usp_Admin_SetSiteAccess, SEC.vSiteAccessGrant.
 No existing scope row is changed or deleted by this migration.
*/
SET NOCOUNT ON;
GO

IF DB_NAME() <> N'FVN_PCTP'
   OR OBJECT_ID(N'SEC.RoleDataScope', N'U') IS NULL OR OBJECT_ID(N'SEC.UserDataScope', N'U') IS NULL
   OR OBJECT_ID(N'SEC.AdminAudit', N'U') IS NULL OR OBJECT_ID(N'SEC.UserRole', N'U') IS NULL OR OBJECT_ID(N'SEC.Role', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 091 must run in FVN_PCTP after the security migrations (037+) and migration 014 (dbo.FVN_PCTPSite). Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ------------------------------------------------------------------ 1. effective Site access of a role / account */
IF OBJECT_ID(N'SEC.fn_SiteAccess', N'IF') IS NOT NULL DROP FUNCTION SEC.fn_SiteAccess;
GO
CREATE FUNCTION SEC.fn_SiteAccess(@TargetType varchar(4), @TargetId bigint)
RETURNS TABLE
AS
RETURN
(
    WITH Scope AS
    (
        SELECT Source = CONVERT(varchar(6), 'DIRECT'), FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed
        FROM SEC.RoleDataScope WHERE @TargetType = 'ROLE' AND RoleId = CONVERT(int, @TargetId)
        UNION ALL
        SELECT 'DIRECT', FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed
        FROM SEC.UserDataScope WHERE @TargetType = 'USER' AND UserId = @TargetId
        UNION ALL
        SELECT 'ROLE', s.FunctionCode, s.ScopeType, s.ScopeValue, s.SiteCode, s.IsAllowed
        FROM SEC.UserRole ur
        JOIN SEC.Role r ON r.RoleId = ur.RoleId AND r.IsActive = 1
        JOIN SEC.RoleDataScope s ON s.RoleId = r.RoleId
        WHERE @TargetType = 'USER' AND ur.UserId = @TargetId
    ),
    Facts AS
    (
        SELECT  s.SiteCode, s.SiteName,
                ViaDirect = CASE WHEN EXISTS (SELECT 1 FROM Scope c WHERE c.Source = 'DIRECT' AND c.FunctionCode IS NULL AND c.IsAllowed = 1
                                              AND c.ScopeType = 'SITE' AND c.ScopeValue = s.SiteCode) THEN 1 ELSE 0 END,
                ViaRole   = CASE WHEN EXISTS (SELECT 1 FROM Scope c WHERE c.Source = 'ROLE' AND c.FunctionCode IS NULL AND c.IsAllowed = 1
                                              AND ((c.ScopeType = 'SITE' AND c.ScopeValue = s.SiteCode)
                                                   OR (c.ScopeType = 'ALL' AND (c.SiteCode IS NULL OR c.SiteCode = s.SiteCode)))) THEN 1 ELSE 0 END,
                ViaAllScope = CASE WHEN EXISTS (SELECT 1 FROM Scope c WHERE c.Source = 'DIRECT' AND c.FunctionCode IS NULL AND c.IsAllowed = 1
                                                AND c.ScopeType = 'ALL' AND (c.SiteCode IS NULL OR c.SiteCode = s.SiteCode)) THEN 1 ELSE 0 END,
                IsDenied = CASE WHEN EXISTS (SELECT 1 FROM Scope d WHERE d.FunctionCode IS NULL AND d.IsAllowed = 0
                                             AND d.ScopeType = 'SITE' AND d.ScopeValue = s.SiteCode) THEN 1 ELSE 0 END,
                DeniedByRole = CASE WHEN EXISTS (SELECT 1 FROM Scope d WHERE d.Source = 'ROLE' AND d.FunctionCode IS NULL AND d.IsAllowed = 0
                                                 AND d.ScopeType = 'SITE' AND d.ScopeValue = s.SiteCode) THEN 1 ELSE 0 END,
                FunctionExceptions = (SELECT COUNT(*) FROM Scope e
                                      WHERE e.Source = 'DIRECT' AND e.FunctionCode IS NOT NULL AND e.ScopeType IN ('SITE', 'ALL')
                                        AND (e.ScopeType = 'ALL' OR e.ScopeValue = s.SiteCode OR e.SiteCode = s.SiteCode))
        FROM dbo.FVN_PCTPSite s
        WHERE s.IsActive = 1
    )
    SELECT  f.SiteCode, f.SiteName,
            IsGranted = CONVERT(bit, CASE WHEN f.IsDenied = 0 AND (f.ViaDirect = 1 OR f.ViaRole = 1 OR f.ViaAllScope = 1) THEN 1 ELSE 0 END),
            ViaDirect = CONVERT(bit, f.ViaDirect), ViaRole = CONVERT(bit, f.ViaRole), ViaAllScope = CONVERT(bit, f.ViaAllScope),
            IsDenied = CONVERT(bit, f.IsDenied), DeniedByRole = CONVERT(bit, f.DeniedByRole),
            f.FunctionExceptions
    FROM Facts f
);
GO

/* ------------------------------------------------------------------ 2. list */
IF OBJECT_ID(N'SEC.usp_Admin_ListSiteAccess', N'P') IS NOT NULL DROP PROCEDURE SEC.usp_Admin_ListSiteAccess;
GO
CREATE PROCEDURE SEC.usp_Admin_ListSiteAccess
    @TargetType varchar(4),   -- ROLE | USER
    @TargetId bigint
AS
BEGIN
    SET NOCOUNT ON;
    IF @TargetType NOT IN ('ROLE', 'USER') THROW 54910, 'TargetType must be ROLE or USER.', 1;
    SELECT SiteCode, SiteName, IsGranted, ViaDirect, ViaRole, ViaAllScope, IsDenied, DeniedByRole, FunctionExceptions
    FROM SEC.fn_SiteAccess(@TargetType, @TargetId)
    ORDER BY SiteCode;
END;
GO

/* ------------------------------------------------------------------ 3. set */
IF OBJECT_ID(N'SEC.usp_Admin_SetSiteAccess', N'P') IS NOT NULL DROP PROCEDURE SEC.usp_Admin_SetSiteAccess;
GO
CREATE PROCEDURE SEC.usp_Admin_SetSiteAccess
    @TargetType varchar(4),    -- ROLE | USER
    @TargetId bigint,
    @SiteCode nvarchar(30),
    @Mode varchar(7),          -- GRANT | REVOKE | INHERIT
    @ActorUserId bigint
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @TargetType NOT IN ('ROLE', 'USER') THROW 54911, 'TargetType must be ROLE or USER.', 1;
    IF @Mode NOT IN ('GRANT', 'REVOKE', 'INHERIT') THROW 54919, 'Mode must be GRANT, REVOKE or INHERIT.', 1;
    SET @SiteCode = NULLIF(LTRIM(RTRIM(ISNULL(@SiteCode, N''))), N'');
    IF @SiteCode IS NULL THROW 54912, 'Site is required.', 1;
    SELECT @SiteCode = SiteCode FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1;   -- canonical casing
    IF @@ROWCOUNT = 0 THROW 54913, 'Site must reference an active PCTP site.', 1;
    IF NOT EXISTS (SELECT 1 FROM SEC.UserAccount WHERE UserId = @ActorUserId) THROW 54920, 'Actor account does not exist.', 1;

    IF @TargetType = 'ROLE'
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM SEC.Role WHERE RoleId = CONVERT(int, @TargetId)) THROW 54914, 'Role does not exist.', 1;
        IF @Mode <> 'GRANT' AND EXISTS (SELECT 1 FROM SEC.Role WHERE RoleId = CONVERT(int, @TargetId) AND RoleCode = 'SYSTEM_ADMIN')
            THROW 54915, 'System administrator data scope cannot be revoked.', 1;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM SEC.UserAccount WHERE UserId = @TargetId) THROW 54916, 'Target account does not exist.', 1;
        IF EXISTS (SELECT 1 FROM SEC.UserRole ur JOIN SEC.Role r ON r.RoleId = ur.RoleId
                   WHERE ur.UserId = @TargetId AND r.RoleCode = 'SYSTEM_ADMIN')
            THROW 54917, 'Direct data scopes of a SYSTEM_ADMIN account cannot be changed.', 1;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Lock int, @Res nvarchar(200) = CONCAT(N'SEC_SITE_ACCESS|', @TargetType, N'|', CONVERT(nvarchar(30), @TargetId));
        EXEC @Lock = sys.sp_getapplock @Resource = @Res, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Lock < 0 THROW 54921, 'Another Site access change for this target is in progress. Try again.', 1;

        DECLARE @Before nvarchar(max) =
            (SELECT SiteCode, IsGranted, ViaDirect, ViaRole, ViaAllScope, IsDenied FROM SEC.fn_SiteAccess(@TargetType, @TargetId)
             WHERE SiteCode = @SiteCode FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);

        -- the target's own function-wide rows for this Site (allow or deny) are always rewritten from scratch
        IF @TargetType = 'ROLE'
            DELETE SEC.RoleDataScope
            WHERE RoleId = CONVERT(int, @TargetId) AND FunctionCode IS NULL AND ScopeType = 'SITE' AND ScopeValue = @SiteCode;
        ELSE
            DELETE SEC.UserDataScope
            WHERE UserId = @TargetId AND FunctionCode IS NULL AND ScopeType = 'SITE' AND ScopeValue = @SiteCode;

        IF @Mode = 'GRANT'
        BEGIN
            IF @TargetType = 'ROLE'
                INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                VALUES (CONVERT(int, @TargetId), NULL, 'SITE', @SiteCode, NULL, 1);
            ELSE
                INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                VALUES (@TargetId, NULL, 'SITE', @SiteCode, NULL, 1);
        END
        ELSE IF @Mode = 'REVOKE'
        BEGIN
            -- Deleting the allow row is enough unless the Site still comes from an ALL scope or (account) from a role:
            -- then only an explicit deny really removes it.
            IF EXISTS (SELECT 1 FROM SEC.fn_SiteAccess(@TargetType, @TargetId) WHERE SiteCode = @SiteCode AND IsGranted = 1)
            BEGIN
                IF @TargetType = 'ROLE'
                    INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                    VALUES (CONVERT(int, @TargetId), NULL, 'SITE', @SiteCode, NULL, 0);
                ELSE
                    INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                    VALUES (@TargetId, NULL, 'SITE', @SiteCode, NULL, 0);
            END
        END

        DECLARE @Granted bit, @Denied bit, @DeniedByRole bit;
        SELECT @Granted = IsGranted, @Denied = IsDenied, @DeniedByRole = DeniedByRole
        FROM SEC.fn_SiteAccess(@TargetType, @TargetId) WHERE SiteCode = @SiteCode;

        IF @Mode = 'GRANT' AND ISNULL(@Granted, 0) = 0
            THROW 54918, 'Site is still denied by another source (a role deny). Remove that deny first; nothing was changed.', 1;
        IF @Mode = 'REVOKE' AND ISNULL(@Granted, 0) = 1
            THROW 54922, 'Site is still granted after revoke; nothing was changed.', 1;

        INSERT SEC.AdminAudit(ActorUserId, EventCode, TargetType, TargetId, BeforeJson, AfterJson)
        VALUES (@ActorUserId,
                CASE @Mode WHEN 'GRANT' THEN 'SITE_ACCESS_GRANTED' WHEN 'REVOKE' THEN 'SITE_ACCESS_REVOKED' ELSE 'SITE_ACCESS_INHERITED' END,
                @TargetType, CONVERT(nvarchar(100), @TargetId), @Before,
                (SELECT SiteCode, IsGranted, ViaDirect, ViaRole, ViaAllScope, IsDenied, @Mode AS Mode
                 FROM SEC.fn_SiteAccess(@TargetType, @TargetId) WHERE SiteCode = @SiteCode FOR JSON PATH, WITHOUT_ARRAY_WRAPPER));

        COMMIT TRANSACTION;

        SELECT SiteCode, SiteName, IsGranted, ViaDirect, ViaRole, ViaAllScope, IsDenied, DeniedByRole, FunctionExceptions
        FROM SEC.fn_SiteAccess(@TargetType, @TargetId) WHERE SiteCode = @SiteCode;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ------------------------------------------------------------------ 4. flat read model */
IF OBJECT_ID(N'SEC.vSiteAccessGrant', N'V') IS NOT NULL DROP VIEW SEC.vSiteAccessGrant;
GO
CREATE VIEW SEC.vSiteAccessGrant
AS
SELECT SourceType = CONVERT(varchar(4), 'ROLE'), SourceId = CONVERT(bigint, r.RoleId), SourceName = ro.RoleName,
       r.FunctionCode, r.ScopeType, r.ScopeValue, r.SiteCode, r.IsAllowed,
       IsFunctionWide = CONVERT(bit, CASE WHEN r.FunctionCode IS NULL THEN 1 ELSE 0 END)
FROM SEC.RoleDataScope r JOIN SEC.Role ro ON ro.RoleId = r.RoleId
WHERE r.ScopeType IN ('SITE', 'ALL')
UNION ALL
SELECT 'USER', u.UserId, ua.UserName, u.FunctionCode, u.ScopeType, u.ScopeValue, u.SiteCode, u.IsAllowed,
       CONVERT(bit, CASE WHEN u.FunctionCode IS NULL THEN 1 ELSE 0 END)
FROM SEC.UserDataScope u JOIN SEC.UserAccount ua ON ua.UserId = u.UserId
WHERE u.ScopeType IN ('SITE', 'ALL');
GO

/* ------------------------------------------------------------------ 5. registry */
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '091')
    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('091', N'Site access administration: function-wide Site grants per role / account (rev 2)');
GO

/* ------------------------------------------------------------------ 6. result */
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '091';
GO

/* ------------------------------------------------------------------ 7. PRE-FLIGHT (read-only) - read before deploying the new application build
   Until now an account's function-wide rows REPLACED its role policy for every function. From this release an account's
   function-wide SITE rows are ADDITIVE (role Sites + direct Sites - denies), which is what "one account, several Sites" needs.
   An account that was RESTRICTED by a direct SITE allow-list while its role grants ALL / more Sites would therefore WIDEN.
   Fix such accounts BEFORE deploying: add explicit denies with usp_Admin_SetSiteAccess @Mode = 'REVOKE'. */
SELECT  ua.UserId, ua.UserName,
        DirectSites = STUFF((SELECT N', ' + d.ScopeValue FROM SEC.UserDataScope d
                             WHERE d.UserId = ua.UserId AND d.FunctionCode IS NULL AND d.ScopeType = 'SITE' AND d.IsAllowed = 1
                             FOR XML PATH(N''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N''),
        RoleGrantsAll = CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM SEC.UserRole ur JOIN SEC.Role r ON r.RoleId = ur.RoleId AND r.IsActive = 1
                                                       JOIN SEC.RoleDataScope s ON s.RoleId = r.RoleId
                                                       WHERE ur.UserId = ua.UserId AND s.ScopeType = 'ALL' AND s.IsAllowed = 1 AND s.SiteCode IS NULL
                                                         ) THEN 1 ELSE 0 END),
        RoleOnlySites = STUFF((SELECT DISTINCT N', ' + s.ScopeValue
                               FROM SEC.UserRole ur JOIN SEC.Role r ON r.RoleId = ur.RoleId AND r.IsActive = 1
                               JOIN SEC.RoleDataScope s ON s.RoleId = r.RoleId
                               WHERE ur.UserId = ua.UserId AND s.ScopeType = 'SITE' AND s.IsAllowed = 1
                                 AND NOT EXISTS (SELECT 1 FROM SEC.UserDataScope d WHERE d.UserId = ua.UserId AND d.FunctionCode IS NULL
                                                 AND d.ScopeType = 'SITE' AND d.IsAllowed = 1 AND d.ScopeValue = s.ScopeValue)
                               FOR XML PATH(N''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N''),
        Note = N'Direct function-wide SITE rows exist: these accounts WIDEN to role Sites after the new build. Review.'
FROM    SEC.UserAccount ua
WHERE   EXISTS (SELECT 1 FROM SEC.UserDataScope d WHERE d.UserId = ua.UserId AND d.FunctionCode IS NULL
                AND d.ScopeType = 'SITE' AND d.IsAllowed = 1)
ORDER BY ua.UserName;
GO

SET NOEXEC OFF;
GO
