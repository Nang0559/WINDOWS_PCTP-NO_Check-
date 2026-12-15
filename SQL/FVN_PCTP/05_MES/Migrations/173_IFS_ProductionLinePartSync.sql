/*
 Migration 173: synchronize IFS "Production Line by Part" (frmProductionLinePart, LU ProductionLinePart) and use it as the
 gate "this product part may be produced on this production line" when a shift production plan is uploaded.

 IFS model:
   Production Line (CONTRACT, PRODUCTION_LINE)                  -> IFS.FVN_ProductionLine (migration 067)
   Production Line by Part (CONTRACT, PART_NO, PRODUCTION_LINE) -> IFS.FVN_ProductionLinePart (this migration)

 1. IFS.FVN_ProductionLinePart            read-only mirror, key (SiteCode, ProductionLineCode, PartNo).
                                          Staging layout: SiteCode = CONTRACT, PartNo = PART_NO, AlternativeNo = PRODUCTION_LINE.
 2. IFS.FVN_SyncBatch.ProductionLinePartRows, CK_IFS_Stage_Entity accepts 'PRODUCTION_LINE_PART'.
 3. IFS.usp_ApplyProductionLinePartBatch  separate apply (IFS.usp_ApplySyncBatch is NOT modified). Rows that disappear from
                                          IFS are flagged IsPresentInIfs = 0, never deleted.
 4. MES.vw_FVN_ProductionLinePartStatus   per (Site, Line): number of parts, mapping status.
 5. MES.usp_FVN_ProductionPlan_ImportRow  patched (same anchor technique as migration 075): SQL is the final gate.
      - 59201: the line has no synchronized part list (sync PRODUCTION_LINE_PART first). Fail closed, never "allow all".
      - 59202: the product part is not assigned to the selected line in IFS.

 Policy: sync never creates or changes MES mapping rows. Users correct the assignment in IFS and synchronize again.
 Apply after 075 and 097, in FVN_PCTP. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59200, 'Migration 173 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59203, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '075')
    THROW 59204, 'Migration 075 (production line / mapping consistency) must be applied before 173.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    THROW 59205, 'Migration 097 (IFS sales part sync) must be applied before 173.', 1;
IF OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
    THROW 59206, 'IFS synchronization objects are missing.', 1;
IF OBJECT_ID(N'IFS.FVN_ProductionLine', N'U') IS NULL
    THROW 59207, 'IFS.FVN_ProductionLine is missing (migration 067).', 1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow', N'P') IS NULL
    THROW 59208, 'MES.usp_FVN_ProductionPlan_ImportRow is missing (migration 033).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '173')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. mirror */
    IF OBJECT_ID(N'IFS.FVN_ProductionLinePart', N'U') IS NULL
        CREATE TABLE IFS.FVN_ProductionLinePart
        (
            SiteCode           nvarchar(30)  NOT NULL,   /* IFS CONTRACT */
            ProductionLineCode nvarchar(30)  NOT NULL,   /* IFS PRODUCTION_LINE */
            PartNo             nvarchar(100) NOT NULL,   /* IFS PART_NO (inventory part produced on the line) */
            IsPresentInIfs     bit           NOT NULL CONSTRAINT DF_IFS_FVN_ProductionLinePart_Present DEFAULT (1),
            SourceRowKey       nvarchar(200) NULL,
            SourceObjVersion   nvarchar(56)  NULL,
            SourceHash         varbinary(32) NULL,
            SourcePayloadJson  nvarchar(max) NULL,
            LastSeenBatchId    bigint        NULL,
            SyncedAtUtc        datetime2(3)  NOT NULL CONSTRAINT DF_IFS_FVN_ProductionLinePart_Synced DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_IFS_FVN_ProductionLinePart PRIMARY KEY (SiteCode, ProductionLineCode, PartNo)
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'IFS.FVN_ProductionLinePart') AND name = N'IX_IFS_FVN_ProductionLinePart_Part')
        CREATE INDEX IX_IFS_FVN_ProductionLinePart_Part ON IFS.FVN_ProductionLinePart (SiteCode, PartNo, ProductionLineCode);

    /* ---------------------------------------------------------------- 2. batch counts and staging check */
    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'ProductionLinePartRows') IS NULL
        EXEC(N'ALTER TABLE IFS.FVN_SyncBatch ADD ProductionLinePartRows int NOT NULL CONSTRAINT DF_IFS_FVN_SyncBatch_ProdLinePartRows DEFAULT (0);');

    IF EXISTS (SELECT 1 FROM sys.check_constraints
               WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow') AND name = N'CK_IFS_Stage_Entity')
        ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;
    ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
        (EntityName IN ('PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
                        'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION','CUSTOMER',
                        'SALES_PART','SALES_PART_CROSS_REF','PRODUCTION_LINE_PART'));

    /* ---------------------------------------------------------------- 3. apply procedure */
    IF OBJECT_ID(N'IFS.usp_ApplyProductionLinePartBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplyProductionLinePartBatch;
    EXEC(N'
    CREATE PROCEDURE IFS.usp_ApplyProductionLinePartBatch
        @SyncBatchId bigint
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        BEGIN TRY
            BEGIN TRANSACTION;

            DECLARE @Lock int;
            EXEC @Lock = sys.sp_getapplock @Resource = ''IFS_PRODUCTION_LINE_PART_SYNC'', @LockMode = ''Exclusive'',
                @LockOwner = ''Transaction'', @LockTimeout = 0;
            IF @Lock < 0 THROW 59210, ''Another production line part synchronization is already applying.'', 1;

            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SyncBatch WITH (UPDLOCK, HOLDLOCK)
                           WHERE SyncBatchId = @SyncBatchId AND Status IN (''STAGED'', ''APPLIED''))
                THROW 59211, ''Sync batch must be STAGED (or already APPLIED) before production line part apply.'', 1;

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''PRODUCTION_LINE_PART''
                         AND NULLIF(LTRIM(RTRIM(AlternativeNo)), N'''') IS NULL)
                THROW 59212, ''PRODUCTION_LINE_PART row without PRODUCTION_LINE.'', 1;
            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''PRODUCTION_LINE_PART''
                       GROUP BY SiteCode, AlternativeNo, PartNo HAVING COUNT(*) > 1)
                THROW 59213, ''Duplicate (CONTRACT, PRODUCTION_LINE, PART_NO) found in PRODUCTION_LINE_PART staging.'', 1;

            MERGE IFS.FVN_ProductionLinePart AS t
            USING (SELECT s.SiteCode, s.AlternativeNo AS ProductionLineCode, s.PartNo,
                          s.SourceRowKey, s.SourceObjVersion, s.SourceHash, s.PayloadJson
                   FROM IFS.FVN_SyncStageRow s
                   WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''PRODUCTION_LINE_PART'') AS src
               ON t.SiteCode = src.SiteCode AND t.ProductionLineCode = src.ProductionLineCode AND t.PartNo = src.PartNo
            WHEN MATCHED THEN UPDATE SET
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.PayloadJson,
                LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, ProductionLineCode, PartNo, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash,
                 SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.ProductionLineCode, src.PartNo, 1, src.SourceRowKey, src.SourceObjVersion,
                        src.SourceHash, src.PayloadJson, @SyncBatchId);

            /* Only a batch that actually carried this entity may retire rows (a selective sync of other entities must not). */
            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow WHERE SyncBatchId = @SyncBatchId AND EntityName = ''PRODUCTION_LINE_PART'')
                UPDATE IFS.FVN_ProductionLinePart SET IsPresentInIfs = 0
                WHERE ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* ---------------------------------------------------------------- 4. status view */
    IF OBJECT_ID(N'MES.vw_FVN_ProductionLinePartStatus', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionLinePartStatus;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_ProductionLinePartStatus
    AS
    /* One row per IFS production line of a Site: how many parts IFS assigns to it and whether the LOT mapping is active.
       PartCount = 0 means the plan upload is refused for that line until PRODUCTION_LINE_PART is synchronized. */
    SELECT l.SiteCode, l.ProductionLineCode, l.Description,
           (SELECT COUNT(*) FROM IFS.FVN_ProductionLinePart p
             WHERE p.SiteCode = l.SiteCode AND p.ProductionLineCode = l.ProductionLineCode AND p.IsPresentInIfs = 1) AS PartCount,
           CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ProductionLotCodeMap m
                                           WHERE m.SiteCode = l.SiteCode AND m.PlanProductionLineCode = l.ProductionLineCode AND m.IsActive = 1)
                             THEN 1 ELSE 0 END) AS HasActiveLotMap,
           l.IsActive AS LineIsActive
    FROM IFS.FVN_ProductionLine AS l;');

    /* ---------------------------------------------------------------- 5. SQL gate in the plan import procedure */
    DECLARE @ImportDefinition nvarchar(max) =
        OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow', N'P'));
    IF @ImportDefinition IS NULL
        THROW 59214, 'Cannot read MES.usp_FVN_ProductionPlan_ImportRow.', 1;

    DECLARE @Anchor nvarchar(500) =
        N'IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@ProductPartNo AND UnitMeas=@UomCode)';
    DECLARE @Pos int = CHARINDEX(@Anchor, @ImportDefinition);
    IF @Pos = 0
        THROW 59215, 'Cannot locate the product part validation in the plan import procedure.', 1;
    IF CHARINDEX(@Anchor, @ImportDefinition, @Pos + LEN(@Anchor)) > 0
        THROW 59216, 'Plan import procedure contains duplicate validation anchors; inspect it manually.', 1;

    IF CHARINDEX(N'IFS.FVN_ProductionLinePart', @ImportDefinition) = 0
    BEGIN
        SET @ImportDefinition = STUFF(@ImportDefinition, @Pos, 0,
            N'IF NOT EXISTS(SELECT 1 FROM IFS.FVN_ProductionLinePart WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND IsPresentInIfs=1)' + CHAR(13) + CHAR(10) +
            N'   THROW 59201, ''Production line has no synchronized part list. Synchronize PRODUCTION_LINE_PART (IFS Production Line by Part) first.'', 1;' + CHAR(13) + CHAR(10) +
            N'  IF NOT EXISTS(SELECT 1 FROM IFS.FVN_ProductionLinePart WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND PartNo=@ProductPartNo AND IsPresentInIfs=1)' + CHAR(13) + CHAR(10) +
            N'   THROW 59202, ''Product part is not assigned to this production line in IFS (Production Line by Part).'', 1;' + CHAR(13) + CHAR(10) +
            N'  ');
    END;

    /* Same header normalisation as migration 075: keep the text from PROC on and prefix ALTER. */
    DECLARE @ProcPos int = PATINDEX(N'%PROC%', @ImportDefinition COLLATE Latin1_General_100_CI_AS);
    DECLARE @HeaderPrefix nvarchar(50) = CASE WHEN @ProcPos > 1
        THEN UPPER(REPLACE(REPLACE(REPLACE(REPLACE(LEFT(@ImportDefinition, @ProcPos - 1), CHAR(13), N''), CHAR(10), N''), CHAR(9), N''), N' ', N'')) END;
    IF @HeaderPrefix IS NULL OR @HeaderPrefix NOT IN (N'CREATE', N'ALTER', N'CREATEORALTER')
        THROW 59217, 'MES.usp_FVN_ProductionPlan_ImportRow: cannot recognise the procedure header (expected CREATE / ALTER / CREATE OR ALTER PROCEDURE).', 1;
    SET @ImportDefinition = STUFF(@ImportDefinition, 1, @ProcPos - 1, N'ALTER ');
    EXEC sys.sp_executesql @ImportDefinition;

    /* Post-check: the live definition must now contain the gate. */
    IF CHARINDEX(N'IFS.FVN_ProductionLinePart', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow', N'P'))) = 0
        THROW 59218, 'Plan import procedure was not patched with the production line part gate.', 1;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('173', N'IFS PRODUCTION_LINE_PART sync and production plan part-to-line gate');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '173';
GO
