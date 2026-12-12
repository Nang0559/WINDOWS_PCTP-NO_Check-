/*
 Migration 181: REPAIR of the "Chot ke hoach" (plan -> FIRM) procedure chain that migration 038 was supposed to install.

 Symptom (screen "Ke hoach san xuat", button "Chot ke hoach"):
   Could not find stored procedure 'MES.usp_FVN_ProductionPlan_Firm'.
 Cause:
   ProductionWorkflowRepository.Transition calls MES.usp_FVN_ProductionPlan_Firm for PLAN -> FIRM (ToStatus = 20). That procedure exists
   ONLY in migration 038. 038 could not install it on a database that already has migration 034:
     - 038 runs "CREATE PROCEDURE MES.usp_FVN_GenerateComponentDemandV2", but 034 already created that procedure -> error 2714
       ("There is already an object named ..."); the whole 038 transaction rolls back, so usp_FVN_ProductionPlan_Firm and the FIRM trigger
       are never created; or
     - 038 was recorded in MES.FVN_SchemaMigration by hand / the database was restored without the procedures (039, 046 and 047 only check
       that the '038' registry row exists, so they ran anyway).
   Either way the registry says 038 is applied while the objects are missing, so re-running 038 is a no-op (RETURN) or fails again.

 Fix (object based, NOT gated by the '038' registry row; safe to run more than once):
   1. MES.usp_FVN_GenerateComponentDemandV2  -> idempotent wrapper (locks the plan line, returns the existing demand instead of throwing
      53406, otherwise delegates to the base generator MES.usp_FVN_GenerateComponentDemand from 033 / 096). CREATE when missing, ALTER when
      the 034 / 096 non-idempotent version is live.
   2. MES.usp_FVN_ProductionPlan_Firm        -> CREATE when missing, ALTER otherwise. Same body as 038: generates component demand for every
      plan line, then calls MES.usp_FVN_ProductionWorkflow_Transition (036) in the same transaction.
   3. MES.tr_FVN_ProductionPlan_GenerateComponentDemand -> CREATE when missing, ALTER otherwise. Same body as 038.
 Tables, views, the shared transition engine (036), the base generator (033 / 096) and the application are untouched.

 After this migration a FIRM can still be refused for DATA reasons, which are different errors and are expected:
   53407 no effective IFS BOM for the product / plan date, 53408 more than one effective BOM alternative, 53409 BOM has no usable
   inventory component rows for the Site, 53616 (transition guard). Fix the IFS BOM sync / master data for that product, then press
   "Chot ke hoach" again.

 SQL Server 2016 compatible (no CREATE OR ALTER). Apply after 036 (and 033, 096) in FVN_PCTP. Rollback: Rollback/181_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 53900, 'Migration 181 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 53901, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionPlan', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionPlanLine', N'U') IS NULL
    THROW 53902, 'Production plan tables are missing (migration 033).', 1;
IF OBJECT_ID(N'MES.FVN_ComponentDemandHeader', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentDemandLine', N'U') IS NULL
    THROW 53903, 'Component-demand tables are missing (migration 033).', 1;
IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand', N'P') IS NULL
    THROW 53904, 'Base component-demand generator MES.usp_FVN_GenerateComponentDemand is missing (migration 033).', 1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionWorkflow_Transition', N'P') IS NULL
    THROW 53905, 'MES.usp_FVN_ProductionWorkflow_Transition is missing (migration 036).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181')
   AND OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm', N'P') IS NOT NULL
   AND OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NOT NULL
   AND OBJECT_ID(N'MES.tr_FVN_ProductionPlan_GenerateComponentDemand', N'TR') IS NOT NULL
    RETURN;   /* same batch as the work below: RETURN must skip it (a GO here would let the next batch run again) */

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Sql nvarchar(max);

    /* ---- 1. idempotent demand generator (wrapper over the base generator) ---- */
    SET @Sql = N'
    CREATE PROCEDURE MES.usp_FVN_GenerateComponentDemandV2
        @ProductionPlanLineId bigint,
        @CreatedBy nvarchar(100)
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        IF @ProductionPlanLineId <= 0
            THROW 53810, ''ProductionPlanLineId must be positive.'', 1;
        IF NULLIF(LTRIM(RTRIM(@CreatedBy)), N'''') IS NULL
            THROW 53811, ''CreatedBy is required.'', 1;

        DECLARE @DemandId bigint, @PlanStatus varchar(20), @WorkflowStatusCode int;

        BEGIN TRY
            BEGIN TRANSACTION;

            SELECT @PlanStatus = p.Status,
                   @WorkflowStatusCode = p.WorkflowStatusCode
            FROM MES.FVN_ProductionPlanLine l WITH (UPDLOCK, HOLDLOCK)
            JOIN MES.FVN_ProductionPlan p WITH (UPDLOCK, HOLDLOCK)
              ON p.ProductionPlanId = l.ProductionPlanId
            WHERE l.ProductionPlanLineId = @ProductionPlanLineId;

            IF @PlanStatus IS NULL
                THROW 53812, ''Production plan line was not found.'', 1;
            IF ISNULL(@WorkflowStatusCode, 0) <> 20 AND @PlanStatus <> ''FIRM''
                THROW 53813, ''Component demand is generated only after the production plan becomes FIRM.'', 1;

            SELECT @DemandId = ComponentDemandId
            FROM MES.FVN_ComponentDemandHeader WITH (UPDLOCK, HOLDLOCK)
            WHERE ProductionPlanLineId = @ProductionPlanLineId;

            IF @DemandId IS NULL
            BEGIN
                EXEC MES.usp_FVN_GenerateComponentDemand
                    @ProductionPlanLineId = @ProductionPlanLineId,
                    @CreatedBy = @CreatedBy;

                SELECT @DemandId = ComponentDemandId
                FROM MES.FVN_ComponentDemandHeader
                WHERE ProductionPlanLineId = @ProductionPlanLineId;
            END;

            IF @DemandId IS NULL
                THROW 53814, ''Component demand generator returned without creating a demand header.'', 1;

            COMMIT TRANSACTION;

            SELECT @DemandId AS ComponentDemandId,
                   COUNT(*) AS ComponentCount
            FROM MES.FVN_ComponentDemandLine
            WHERE ComponentDemandId = @DemandId;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH;
    END';
    IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NOT NULL
        SET @Sql = STUFF(@Sql, CHARINDEX(N'CREATE PROCEDURE', @Sql), LEN(N'CREATE'), N'ALTER');
    EXEC(@Sql);

    /* ---- 2. the procedure the "Chot ke hoach" button calls ---- */
    SET @Sql = N'
    CREATE PROCEDURE MES.usp_FVN_ProductionPlan_Firm
        @ProductionPlanId bigint,
        @FromStatus int,
        @ToStatus int,
        @ActorCode nvarchar(100),
        @Reason nvarchar(500) = NULL,
        @CorrelationId uniqueidentifier = NULL
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        IF @ProductionPlanId <= 0 OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
            THROW 53820, ''Plan ID and actor are required.'', 1;
        IF @ToStatus <> 20
            THROW 53821, ''This procedure only supports the transition to FIRM.'', 1;

        BEGIN TRY
            BEGIN TRANSACTION;

            IF NOT EXISTS (
                SELECT 1
                FROM MES.FVN_ProductionPlan WITH (UPDLOCK, HOLDLOCK)
                WHERE ProductionPlanId = @ProductionPlanId
                  AND ISNULL(WorkflowStatusCode, 0) = @FromStatus
            )
                THROW 53822, ''Plan not found or current state has changed.'', 1;

            IF NOT EXISTS (
                SELECT 1 FROM MES.FVN_ProductionPlanLine
                WHERE ProductionPlanId = @ProductionPlanId
            )
                THROW 53823, ''Cannot firm an empty production plan.'', 1;

            DECLARE @LineId bigint;
            DECLARE plan_lines CURSOR LOCAL FAST_FORWARD FOR
                SELECT ProductionPlanLineId
                FROM MES.FVN_ProductionPlanLine WITH (UPDLOCK, HOLDLOCK)
                WHERE ProductionPlanId = @ProductionPlanId
                ORDER BY [LineNo], ProductionPlanLineId;

            OPEN plan_lines;
            FETCH NEXT FROM plan_lines INTO @LineId;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                IF NOT EXISTS (
                    SELECT 1 FROM MES.FVN_ComponentDemandHeader WITH (UPDLOCK, HOLDLOCK)
                    WHERE ProductionPlanLineId = @LineId
                )
                    EXEC MES.usp_FVN_GenerateComponentDemand
                        @ProductionPlanLineId = @LineId,
                        @CreatedBy = @ActorCode;

                FETCH NEXT FROM plan_lines INTO @LineId;
            END;
            CLOSE plan_lines;
            DEALLOCATE plan_lines;

            EXEC MES.usp_FVN_ProductionWorkflow_Transition
                @EntityType = ''PLAN'',
                @EntityId = @ProductionPlanId,
                @RelatedId = NULL,
                @FromStatus = @FromStatus,
                @ToStatus = @ToStatus,
                @ActorCode = @ActorCode,
                @Reason = @Reason,
                @CorrelationId = @CorrelationId;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH;
    END';
    IF OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm', N'P') IS NOT NULL
        SET @Sql = STUFF(@Sql, CHARINDEX(N'CREATE PROCEDURE', @Sql), LEN(N'CREATE'), N'ALTER');
    EXEC(@Sql);

    /* ---- 3. trigger: a plan entering FIRM (by any path) gets its demand, inside the caller transaction ---- */
    SET @Sql = N'
    CREATE TRIGGER MES.tr_FVN_ProductionPlan_GenerateComponentDemand
    ON MES.FVN_ProductionPlan
    AFTER UPDATE
    AS
    BEGIN
        SET NOCOUNT ON;

        DECLARE @PlanId bigint, @Actor nvarchar(100), @LineId bigint;

        DECLARE firm_plans CURSOR LOCAL FAST_FORWARD FOR
            SELECT i.ProductionPlanId, COALESCE(NULLIF(i.CreatedBy, N''''), N''MES'')
            FROM inserted i
            LEFT JOIN deleted d ON d.ProductionPlanId = i.ProductionPlanId
            WHERE (i.Status = ''FIRM'' OR i.WorkflowStatusCode = 20)
              AND (ISNULL(d.WorkflowStatusCode, 0) <> 20 OR ISNULL(d.Status, '''') <> ''FIRM'');

        OPEN firm_plans;
        FETCH NEXT FROM firm_plans INTO @PlanId, @Actor;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            DECLARE plan_lines CURSOR LOCAL FAST_FORWARD FOR
                SELECT ProductionPlanLineId
                FROM MES.FVN_ProductionPlanLine
                WHERE ProductionPlanId = @PlanId
                ORDER BY [LineNo], ProductionPlanLineId;

            OPEN plan_lines;
            FETCH NEXT FROM plan_lines INTO @LineId;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC MES.usp_FVN_GenerateComponentDemandV2
                    @ProductionPlanLineId = @LineId,
                    @CreatedBy = @Actor;
                FETCH NEXT FROM plan_lines INTO @LineId;
            END;
            CLOSE plan_lines;
            DEALLOCATE plan_lines;

            FETCH NEXT FROM firm_plans INTO @PlanId, @Actor;
        END;
        CLOSE firm_plans;
        DEALLOCATE firm_plans;
    END';
    IF OBJECT_ID(N'MES.tr_FVN_ProductionPlan_GenerateComponentDemand', N'TR') IS NOT NULL
        SET @Sql = STUFF(@Sql, CHARINDEX(N'CREATE TRIGGER', @Sql), LEN(N'CREATE'), N'ALTER');
    EXEC(@Sql);

    /* ---- verify: the objects the application needs now exist ---- */
    IF OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm', N'P') IS NULL
        THROW 53906, 'MES.usp_FVN_ProductionPlan_Firm was not created by migration 181.', 1;
    IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NULL
        THROW 53907, 'MES.usp_FVN_GenerateComponentDemandV2 was not created by migration 181.', 1;
    IF CHARINDEX(N'Component demand is generated only after the production plan becomes FIRM',
                 OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P'))) = 0
        THROW 53908, 'MES.usp_FVN_GenerateComponentDemandV2 is not the idempotent wrapper.', 1;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionPlan_GenerateComponentDemand', N'TR') IS NULL
        THROW 53909, 'MES.tr_FVN_ProductionPlan_GenerateComponentDemand was not created by migration 181.', 1;

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181')
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('181', N'Repair FIRM plan procedures: usp_FVN_ProductionPlan_Firm, idempotent demand V2 wrapper, FIRM trigger (038 could not install on a DB with 034)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181';
SELECT o.name, o.type_desc FROM sys.objects o
WHERE o.name IN (N'usp_FVN_ProductionPlan_Firm', N'usp_FVN_GenerateComponentDemandV2', N'tr_FVN_ProductionPlan_GenerateComponentDemand');
GO
