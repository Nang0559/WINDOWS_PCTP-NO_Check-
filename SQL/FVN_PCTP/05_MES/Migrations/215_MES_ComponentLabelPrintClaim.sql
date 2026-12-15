/*
 Migration 215: component label print claim (carton + pallet) and EXECUTE grants for migration 211.

 Why: usp_FVN_ComponentPO_LabelLog (062) / usp_FVN_ComponentPO_PalletLabelLog (063) only DETECT a double first print after the labels are
 already out of the printer (LoggedLots < labels printed). Two users who open "In tem" on the same PO at the same time both receive the same
 unprinted labels. This migration adds a short claim (reservation) taken BEFORE printing:
   - MES.FVN_ComponentLabelClaim                : one active claim per LOT / pallet (unique TargetKind + TargetId), expires after @TtlMinutes.
   - MES.usp_FVN_ComponentLabel_Reserve         : INITIAL print only. Serialized per PO. Returns ClaimToken + the ids this caller may print
                                                  (not yet INITIAL_PRINT, not claimed by someone else). Expired claims are swept first.
   - MES.usp_FVN_ComponentLabel_Release         : drops the claims of a token (user cancelled the preview / printer failed).
   - usp_FVN_ComponentPO_LabelLog / _PalletLabelLog get an optional @ClaimToken (default NULL = old behaviour). With a token the claims of that
     token are removed in the same transaction as the INITIAL_PRINT rows. Result sets and error numbers are unchanged.
 REPRINT never needs a claim (it is a deliberate extra copy, always logged with a reason).

 Grants (the application uses one SQL login; see README "single SQL login"): migration 211 created MES.usp_FVN_ComponentPO_ImportV2 and the table
 type MES.FVN_ComponentPoImportLineV2 without any GRANT. This file grants EXECUTE on them and on the new procedures to role MES_Operator
 (created by 010) and PRINTS which principals really hold EXECUTE, so the DBA can see whether the app login is covered. It does not guess a login.
 SQL Server 2016 RTM compatible (stub + ALTER). Apply after 214. Re-runnable.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59760, 'Migration 215 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '214')
    THROW 59761, 'Migration 214 must be registered before 215.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelLog', N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletLabelLog', N'P') IS NULL
    THROW 59762, 'Component label procedures of migrations 062 / 063 are missing.', 1;
GO

IF OBJECT_ID(N'MES.FVN_ComponentLabelClaim', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ComponentLabelClaim
    (
        ClaimId         bigint IDENTITY(1,1) NOT NULL,
        TargetKind      varchar(10)      NOT NULL,      /* LOT | PALLET */
        TargetId        bigint           NOT NULL,      /* ComponentLotId or ComponentPalletId */
        PurchaseOrderId bigint           NOT NULL,
        ClaimToken      uniqueidentifier NOT NULL,
        ClaimedBy       nvarchar(100)    NOT NULL,
        ClaimedAtUtc    datetime2(3)     NOT NULL CONSTRAINT DF_MES_FVN_ComponentLabelClaim_At DEFAULT (SYSUTCDATETIME()),
        ExpiresAtUtc    datetime2(3)     NOT NULL,
        CONSTRAINT PK_MES_FVN_ComponentLabelClaim PRIMARY KEY (ClaimId),
        CONSTRAINT UQ_MES_FVN_ComponentLabelClaim_Target UNIQUE (TargetKind, TargetId),
        CONSTRAINT CK_MES_FVN_ComponentLabelClaim_Kind CHECK (TargetKind IN ('LOT', 'PALLET'))
    );
    CREATE INDEX IX_MES_FVN_ComponentLabelClaim_Token ON MES.FVN_ComponentLabelClaim (ClaimToken);
    CREATE INDEX IX_MES_FVN_ComponentLabelClaim_Po ON MES.FVN_ComponentLabelClaim (PurchaseOrderId, ExpiresAtUtc);
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLabel_Reserve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLabel_Reserve
    @PurchaseOrderId bigint,
    @TargetKind      varchar(10),               /* LOT | PALLET */
    @TargetIdsJson   nvarchar(max),
    @ClaimedBy       nvarchar(100),
    @TtlMinutes      int = 15
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 54530, 'PurchaseOrderId is required.', 1;
    IF @TargetKind NOT IN ('LOT', 'PALLET') THROW 54531, 'TargetKind must be LOT or PALLET.', 1;
    IF NULLIF(LTRIM(RTRIM(@ClaimedBy)), N'') IS NULL THROW 54532, 'ClaimedBy is required.', 1;
    IF @TtlMinutes IS NULL OR @TtlMinutes < 1 OR @TtlMinutes > 120 THROW 54533, 'TtlMinutes must be between 1 and 120.', 1;
    DECLARE @Ids TABLE (TargetId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint, [value]) FROM OPENJSON(@TargetIdsJson);
    IF NOT EXISTS (SELECT 1 FROM @Ids) THROW 54534, 'Nothing to reserve.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        /* Same PO lock as the LabelLog procedures: reserve / log of one PO never interleave. */
        DECLARE @Lock int = (SELECT TOP (1) 1 FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @PurchaseOrderId);
        IF @Lock IS NULL THROW 54535, 'Component purchase order was not found.', 1;

        DELETE FROM MES.FVN_ComponentLabelClaim WHERE PurchaseOrderId = @PurchaseOrderId AND ExpiresAtUtc <= SYSUTCDATETIME();

        DECLARE @Token uniqueidentifier = NEWID(), @Now datetime2(3) = SYSUTCDATETIME();
        IF @TargetKind = 'LOT'
            INSERT MES.FVN_ComponentLabelClaim (TargetKind, TargetId, PurchaseOrderId, ClaimToken, ClaimedBy, ClaimedAtUtc, ExpiresAtUtc)
            SELECT 'LOT', i.TargetId, @PurchaseOrderId, @Token, @ClaimedBy, @Now, DATEADD(MINUTE, @TtlMinutes, @Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentLot c ON c.ComponentLotId = i.TargetId AND c.Status <> 'CANCELLED'
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId AND l.PurchaseOrderId = @PurchaseOrderId
             WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory y WHERE y.ComponentLotId = i.TargetId AND y.ActionCode = 'INITIAL_PRINT')
               AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLabelClaim k WHERE k.TargetKind = 'LOT' AND k.TargetId = i.TargetId);
        ELSE
            INSERT MES.FVN_ComponentLabelClaim (TargetKind, TargetId, PurchaseOrderId, ClaimToken, ClaimedBy, ClaimedAtUtc, ExpiresAtUtc)
            SELECT 'PALLET', i.TargetId, @PurchaseOrderId, @Token, @ClaimedBy, @Now, DATEADD(MINUTE, @TtlMinutes, @Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId = i.TargetId
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = p.PurchaseOrderLineId AND l.PurchaseOrderId = @PurchaseOrderId
             WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory y WHERE y.ComponentPalletId = i.TargetId AND y.ActionCode = 'INITIAL_PRINT')
               AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLabelClaim k WHERE k.TargetKind = 'PALLET' AND k.TargetId = i.TargetId);

        SELECT @Token AS ClaimToken, k.TargetId
          FROM MES.FVN_ComponentLabelClaim k WHERE k.ClaimToken = @Token ORDER BY k.TargetId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Release', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLabel_Release AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLabel_Release
    @ClaimToken uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @ClaimToken IS NULL THROW 54536, 'ClaimToken is required.', 1;
    DELETE FROM MES.FVN_ComponentLabelClaim WHERE ClaimToken = @ClaimToken;
    SELECT @@ROWCOUNT AS ReleasedClaims;
END;
GO

/* 062 carton log + optional claim token (all other behaviour identical). */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelLog
    @PurchaseOrderId bigint,
    @ActionCode      varchar(20),
    @Reason          nvarchar(300) = NULL,
    @RequestedBy     nvarchar(100),
    @LotIdsJson      nvarchar(max),
    @ClaimToken      uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ActionCode NOT IN ('INITIAL_PRINT', 'REPRINT') THROW 54521, 'ActionCode must be INITIAL_PRINT or REPRINT.', 1;
    IF @ActionCode = 'REPRINT' AND NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 54522, 'Reprint reason is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@RequestedBy)), N'') IS NULL THROW 54523, 'RequestedBy is required.', 1;
    DECLARE @Ids TABLE (ComponentLotId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint, [value]) FROM OPENJSON(@LotIdsJson);
    IF NOT EXISTS (SELECT 1 FROM @Ids) THROW 54524, 'No LOT to log.', 1;
    IF EXISTS (SELECT 1 FROM @Ids i WHERE NOT EXISTS (
                   SELECT 1 FROM MES.FVN_ComponentLot c
                     JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
                    WHERE c.ComponentLotId = i.ComponentLotId AND l.PurchaseOrderId = @PurchaseOrderId AND c.Status <> 'CANCELLED'))
        THROW 54525, 'A LOT does not belong to this purchase order or is cancelled.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int = (SELECT TOP (1) 1 FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @PurchaseOrderId);
        INSERT MES.FVN_ComponentLotLabelHistory (ComponentLotId, ActionCode, CopyCount, Reason, RequestedBy)
        SELECT i.ComponentLotId, @ActionCode, 1, NULLIF(LTRIM(RTRIM(@Reason)), N''), @RequestedBy
          FROM @Ids i
         WHERE @ActionCode = 'REPRINT'
            OR NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory y
                            WHERE y.ComponentLotId = i.ComponentLotId AND y.ActionCode = 'INITIAL_PRINT');
        DECLARE @Logged int = @@ROWCOUNT;
        IF @ClaimToken IS NOT NULL
            DELETE FROM MES.FVN_ComponentLabelClaim WHERE ClaimToken = @ClaimToken;
        COMMIT TRANSACTION;
        SELECT @Logged AS LoggedLots;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* 063 pallet log + optional claim token. */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletLabelLog
    @PurchaseOrderId bigint,
    @ActionCode      varchar(20),
    @Reason          nvarchar(300) = NULL,
    @RequestedBy     nvarchar(100),
    @PalletIdsJson   nvarchar(max),
    @ClaimToken      uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ActionCode NOT IN ('INITIAL_PRINT', 'REPRINT') THROW 54721, 'ActionCode must be INITIAL_PRINT or REPRINT.', 1;
    IF @ActionCode = 'REPRINT' AND NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 54722, 'Reprint reason is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@RequestedBy)), N'') IS NULL THROW 54723, 'RequestedBy is required.', 1;
    DECLARE @Ids TABLE (ComponentPalletId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint, [value]) FROM OPENJSON(@PalletIdsJson);
    IF NOT EXISTS (SELECT 1 FROM @Ids) THROW 54724, 'No pallet to log.', 1;
    IF EXISTS (SELECT 1 FROM @Ids i WHERE NOT EXISTS (
                   SELECT 1 FROM MES.FVN_ComponentPallet p
                     JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = p.PurchaseOrderLineId
                    WHERE p.ComponentPalletId = i.ComponentPalletId AND l.PurchaseOrderId = @PurchaseOrderId))
        THROW 54725, 'A pallet does not belong to this purchase order.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int = (SELECT TOP (1) 1 FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @PurchaseOrderId);
        INSERT MES.FVN_ComponentPalletLabelHistory (ComponentPalletId, ActionCode, Reason, RequestedBy)
        SELECT i.ComponentPalletId, @ActionCode, NULLIF(LTRIM(RTRIM(@Reason)), N''), @RequestedBy
          FROM @Ids i
         WHERE @ActionCode = 'REPRINT'
            OR NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory y
                            WHERE y.ComponentPalletId = i.ComponentPalletId AND y.ActionCode = 'INITIAL_PRINT');
        DECLARE @Logged int = @@ROWCOUNT;
        IF @ClaimToken IS NOT NULL
            DELETE FROM MES.FVN_ComponentLabelClaim WHERE ClaimToken = @ClaimToken;
        COMMIT TRANSACTION;
        SELECT @Logged AS LoggedPallets;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* Grants: 211 objects + 215 objects, to MES_Operator when that role exists (010). */
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_ImportV2       TO MES_Operator;
    GRANT EXECUTE ON TYPE::MES.FVN_ComponentPoImportLineV2          TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLabel_Reserve     TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLabel_Release     TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_LabelLog       TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_PalletLabelLog TO MES_Operator;
END
ELSE
    PRINT N'WARNING: role MES_Operator does not exist (migration 010 not applied?). No GRANT was made: grant EXECUTE to the application login yourself.';
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '215')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('215', N'Component label print claim (carton + pallet), EXECUTE grants for 211 objects');
GO

/* Who can really EXECUTE the objects the application calls? The application login must appear on every row (directly or through a role). */
SELECT o.name AS ObjectName, o.type_desc AS ObjectType, dp.name AS Grantee, dp.type_desc AS GranteeType, p.state_desc AS PermissionState
FROM (SELECT object_id, name, type_desc FROM sys.objects
       WHERE object_id IN (OBJECT_ID(N'MES.usp_FVN_ComponentPO_ImportV2'), OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve'),
                           OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Release'), OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelLog'),
                           OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletLabelLog'))) AS o
LEFT JOIN sys.database_permissions p ON p.major_id = o.object_id AND p.class = 1 AND p.permission_name = N'EXECUTE'
LEFT JOIN sys.database_principals dp ON dp.principal_id = p.grantee_principal_id
UNION ALL
SELECT t.name, N'TABLE_TYPE', dp.name, dp.type_desc, p.state_desc
FROM sys.table_types t
LEFT JOIN sys.database_permissions p ON p.major_id = t.user_type_id AND p.class = 6 AND p.permission_name = N'EXECUTE'
LEFT JOIN sys.database_principals dp ON dp.principal_id = p.grantee_principal_id
WHERE t.name = N'FVN_ComponentPoImportLineV2'
ORDER BY ObjectName, Grantee;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '215';
GO
