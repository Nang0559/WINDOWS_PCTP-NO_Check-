/*
 Migration 091: Site access is granted where permissions are granted (role / account), once, for every function.

 Principle: every Site has every function (shipping, component warehouse, supplier, customer, production, reports).
 WHAT an account may do comes from function/action permissions; WHERE it may do it comes from its Site grants. One
 account may hold several Sites. A "Site grant" is a function-wide data-scope row:
     FunctionCode = NULL, ScopeType = 'SITE', ScopeValue = <SiteCode>, SiteCode = NULL, IsAllowed = 1
 (the same shape the existing scope model and DocumentSiteResolver already understand). Function-specific Site rows
 remain possible but are exceptions; the administration screen shows how many exceptions an account has.

 This migration adds only administration objects. It does not change or delete any existing scope row.
   - SEC.usp_Admin_ListSiteAccess   list active Sites with granted / denied / exception counts for a role or account
   - SEC.usp_Admin_SetSiteAccess    grant or revoke one Site (function-wide) for a role or account, audited
   - SEC.vSiteAccessGrant           flat read model of every Site grant (role + account, function-wide + exceptions)
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 54900, 'Migration 091 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'SEC.RoleDataScope', N'U') IS NULL
   OR OBJECT_ID(N'SEC.UserDataScope', N'U') IS NULL
   OR OBJECT_ID(N'SEC.AdminAudit', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 54901, 'RBAC objects or MES migration registry are missing. Apply security migrations 037+ first.', 1;
IF OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL
    THROW 54902, 'dbo.FVN_PCTPSite is missing. Apply migration 014 first.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '091')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'SEC.usp_Admin_ListSiteAccess', N'P') IS NOT NULL DROP PROCEDURE SEC.usp_Admin_ListSiteAccess;
    EXEC(N'
    CREATE PROCEDURE SEC.usp_Admin_ListSiteAccess
        @TargetType varchar(4),   -- ROLE | USER
        @TargetId bigint
    AS
    BEGIN
        SET NOCOUNT ON;
        IF @TargetType NOT IN (''ROLE'', ''USER'') THROW 54910, ''TargetType must be ROLE or USER.'', 1;

        ;WITH Scope AS
        (
            SELECT FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed
            FROM SEC.RoleDataScope WHERE @TargetType = ''ROLE'' AND RoleId = CONVERT(int, @TargetId)
            UNION ALL
            SELECT FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed
            FROM SEC.UserDataScope WHERE @TargetType = ''USER'' AND UserId = @TargetId
        )
        SELECT  s.SiteCode,
                s.SiteName,
                IsGranted = CASE WHEN EXISTS (SELECT 1 FROM Scope c WHERE c.FunctionCode IS NULL AND c.IsAllowed = 1
                                              AND ((c.ScopeType = ''SITE'' AND c.ScopeValue = s.SiteCode)
                                                   OR (c.ScopeType = ''ALL'' AND c.SiteCode IS NULL)))
                                  AND NOT EXISTS (SELECT 1 FROM Scope d WHERE d.FunctionCode IS NULL AND d.IsAllowed = 0
                                              AND d.ScopeType = ''SITE'' AND d.ScopeValue = s.SiteCode)
                                 THEN 1 ELSE 0 END,
                ViaAllScope = CASE WHEN EXISTS (SELECT 1 FROM Scope c WHERE c.FunctionCode IS NULL AND c.IsAllowed = 1
                                                AND c.ScopeType = ''ALL'' AND c.SiteCode IS NULL) THEN 1 ELSE 0 END,
                IsDenied = CASE WHEN EXISTS (SELECT 1 FROM Scope d WHERE d.IsAllowed = 0 AND d.ScopeType = ''SITE''
                                             AND d.ScopeValue = s.SiteCode AND d.FunctionCode IS NULL) THEN 1 ELSE 0 END,
                FunctionExceptions = (SELECT COUNT(*) FROM Scope e
                                      WHERE e.FunctionCode IS NOT NULL AND e.ScopeType IN (''SITE'', ''ALL'')
                                        AND (e.ScopeType = ''ALL'' OR e.ScopeValue = s.SiteCode OR e.SiteCode = s.SiteCode))
        FROM    dbo.FVN_PCTPSite s
        WHERE   s.IsActive = 1
        ORDER BY s.SiteCode;
    END');

    IF OBJECT_ID(N'SEC.usp_Admin_SetSiteAccess', N'P') IS NOT NULL DROP PROCEDURE SEC.usp_Admin_SetSiteAccess;
    EXEC(N'
    CREATE PROCEDURE SEC.usp_Admin_SetSiteAccess
        @TargetType varchar(4),   -- ROLE | USER
        @TargetId bigint,
        @SiteCode nvarchar(30),
        @Granted bit,
        @ActorUserId bigint
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        IF @TargetType NOT IN (''ROLE'', ''USER'') THROW 54911, ''TargetType must be ROLE or USER.'', 1;
        IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'''') IS NULL THROW 54912, ''Site is required.'', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
            THROW 54913, ''Site must reference an active PCTP site.'', 1;

        IF @TargetType = ''ROLE''
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM SEC.Role WHERE RoleId = CONVERT(int, @TargetId)) THROW 54914, ''Role does not exist.'', 1;
            IF @Granted = 0 AND EXISTS (SELECT 1 FROM SEC.Role WHERE RoleId = CONVERT(int, @TargetId) AND RoleCode = ''SYSTEM_ADMIN'')
                THROW 54915, ''System administrator data scope cannot be revoked.'', 1;
        END
        ELSE
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM SEC.UserAccount WHERE UserId = @TargetId) THROW 54916, ''Target account does not exist.'', 1;
            IF EXISTS (SELECT 1 FROM SEC.UserRole ur JOIN SEC.Role r ON r.RoleId = ur.RoleId
                       WHERE ur.UserId = @TargetId AND r.RoleCode = ''SYSTEM_ADMIN'')
                THROW 54917, ''Direct data scopes of a SYSTEM_ADMIN account cannot be changed.'', 1;
        END

        BEGIN TRANSACTION;

        IF @TargetType = ''ROLE''
        BEGIN
            -- Always clear the function-wide row(s) for this Site first (allow or deny), then re-add when granting.
            DELETE SEC.RoleDataScope
            WHERE RoleId = CONVERT(int, @TargetId) AND FunctionCode IS NULL AND ScopeType = ''SITE'' AND ScopeValue = @SiteCode;
            IF @Granted = 1
                INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                VALUES (CONVERT(int, @TargetId), NULL, ''SITE'', @SiteCode, NULL, 1);
        END
        ELSE
        BEGIN
            DELETE SEC.UserDataScope
            WHERE UserId = @TargetId AND FunctionCode IS NULL AND ScopeType = ''SITE'' AND ScopeValue = @SiteCode;
            IF @Granted = 1
                INSERT SEC.UserDataScope(UserId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)
                VALUES (@TargetId, NULL, ''SITE'', @SiteCode, NULL, 1);
        END

        INSERT SEC.AdminAudit(ActorUserId, EventCode, TargetType, TargetId, AfterJson)
        VALUES (@ActorUserId,
                CASE WHEN @Granted = 1 THEN ''SITE_ACCESS_GRANTED'' ELSE ''SITE_ACCESS_REVOKED'' END,
                @TargetType, CONVERT(nvarchar(100), @TargetId),
                (SELECT @SiteCode AS SiteCode, @Granted AS Granted FOR JSON PATH, WITHOUT_ARRAY_WRAPPER));
        COMMIT TRANSACTION;
    END');

    IF OBJECT_ID(N'SEC.vSiteAccessGrant', N'V') IS NOT NULL DROP VIEW SEC.vSiteAccessGrant;
    EXEC(N'
    CREATE VIEW SEC.vSiteAccessGrant
    AS
    SELECT SourceType = ''ROLE'', SourceId = CONVERT(bigint, r.RoleId), SourceName = ro.RoleName,
           r.FunctionCode, r.ScopeType, r.ScopeValue, r.SiteCode, r.IsAllowed,
           IsFunctionWide = CONVERT(bit, CASE WHEN r.FunctionCode IS NULL THEN 1 ELSE 0 END)
    FROM SEC.RoleDataScope r JOIN SEC.Role ro ON ro.RoleId = r.RoleId
    WHERE r.ScopeType IN (''SITE'', ''ALL'')
    UNION ALL
    SELECT ''USER'', u.UserId, ua.UserName, u.FunctionCode, u.ScopeType, u.ScopeValue, u.SiteCode, u.IsAllowed,
           CONVERT(bit, CASE WHEN u.FunctionCode IS NULL THEN 1 ELSE 0 END)
    FROM SEC.UserDataScope u JOIN SEC.UserAccount ua ON ua.UserId = u.UserId
    WHERE u.ScopeType IN (''SITE'', ''ALL'')');

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('091', N'Site access administration: function-wide Site grants per role / account');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '091';
GO