/*
 Migration 097: synchronize IFS Sales Part and Sales Part Cross Reference into FVN_PCTP and resolve customer part -> factory part.

 Business model (IFS):
   Inventory Part  (CONTRACT, PART_NO)        the code the FACTORY manages: stock, LOT, FG tem, warehouse.   -> IFS.FVN_InventoryPart (already synced)
   Sales Part      (CONTRACT, CATALOG_NO)     the code SOLD; CATALOG_NO is the sales code, PART_NO links to the Inventory Part, with UoM factors.
   Cross Reference (CUSTOMER_NO, CONTRACT, CATALOG_NO)  the code the CUSTOMER uses (CUSTOMER_PART_NO) for one Sales Part, with customer UoM / factors.
 Finished goods are received, labelled and stored under the INVENTORY (factory) part. The customer code is resolved at delivery:
   (Site, Customer, CustomerPartNo) -> Cross Reference -> Sales Part -> Inventory Part.
 The reverse direction (inventory part -> customer code) is one-to-many, so it is never guessed.

 1. IFS.FVN_SalesPart                      read-only copy of IFSAPP.SALES_PART, key (SiteCode, CatalogNo).
 2. IFS.FVN_SalesPartCrossReference        read-only copy of IFSAPP.SALES_PART_CROSS_REFERENCE, key (SiteCode, CustomerNo, CatalogNo).
                                           Staging layout: SiteCode = CONTRACT, PartNo = CATALOG_NO, AlternativeNo = CUSTOMER_NO.
 3. IFS.FVN_SyncBatch.SalesPartRows / SalesPartCrossRefRows, CK_IFS_Stage_Entity accepts 'SALES_PART', 'SALES_PART_CROSS_REF'.
 4. IFS.usp_ApplySalesPartBatch            separate apply (IFS.usp_ApplySyncBatch is NOT modified); both entities in one transaction.
 5. MES.fn_FVN_ResolveCustomerPart         UNIQUE / AMBIGUOUS / NOT_FOUND (never TOP 1).
 6. MES.vw_FVN_SalesPartStatus             every Sales Part with its Inventory Part check and number of customer references.
 7. MES.vw_FVN_CustomerPartResolve         every active cross reference with its resolution; problems first.

 Policy: sync never creates or changes map rows; these tables are mirrors. IFS column names are read from the JSON payload with
 *_DB / plain variants; a missing key gives NULL, never an error. Apply after 096, in FVN_PCTP. SQL Server 2016 SP1+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57800, 'Migration 097 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 57801, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089')
    THROW 57802, 'Migration 089 (IFS customer sync) must be applied before 097.', 1;
IF OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
    THROW 57803, 'IFS synchronization objects are missing.', 1;
IF OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL
    THROW 57804, 'IFS.FVN_InventoryPart is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. mirrors */
    IF OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL
        CREATE TABLE IFS.FVN_SalesPart
        (
            SiteCode          nvarchar(30)   NOT NULL,   /* IFS CONTRACT */
            CatalogNo         nvarchar(100)  NOT NULL,   /* IFS CATALOG_NO = the SALES part code */
            InventoryPartNo   nvarchar(100)  NULL,       /* IFS PART_NO = the factory (inventory) part */
            Description       nvarchar(800)  NULL,
            SalesUnitMeas     nvarchar(40)   NULL,       /* SALES_UNIT_MEAS */
            PriceUnitMeas     nvarchar(40)   NULL,       /* PRICE_UNIT_MEAS */
            ConvFactor        decimal(24,10) NULL,       /* CONV_FACTOR  (sales UoM -> inventory UoM) */
            InvertedConvFactor decimal(24,10) NULL,      /* INVERTED_CONV_FACTOR */
            CatalogType       nvarchar(40)   NULL,       /* CATALOG_TYPE_DB (INV = inventory part) */
            ActivePart        nvarchar(40)   NULL,       /* ACTIVEIND_DB */
            SalesPartStatus   nvarchar(40)   NULL,
            IsPresentInIfs    bit            NOT NULL CONSTRAINT DF_IFS_FVN_SalesPart_Present DEFAULT (1),
            SourceRowKey      nvarchar(200)  NULL,
            SourceObjVersion  nvarchar(56)   NULL,
            SourceHash        varbinary(32)  NULL,
            SourcePayloadJson nvarchar(max)  NULL,
            LastSeenBatchId   bigint         NULL,
            SyncedAtUtc       datetime2(3)   NOT NULL CONSTRAINT DF_IFS_FVN_SalesPart_Synced DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_IFS_FVN_SalesPart PRIMARY KEY (SiteCode, CatalogNo)
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'IFS.FVN_SalesPart') AND name = N'IX_IFS_FVN_SalesPart_InvPart')
        CREATE INDEX IX_IFS_FVN_SalesPart_InvPart ON IFS.FVN_SalesPart (SiteCode, InventoryPartNo);

    IF OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
        CREATE TABLE IFS.FVN_SalesPartCrossReference
        (
            SiteCode          nvarchar(30)   NOT NULL,   /* IFS CONTRACT */
            CustomerNo        nvarchar(30)   NOT NULL,   /* IFS CUSTOMER_NO */
            CatalogNo         nvarchar(100)  NOT NULL,   /* IFS CATALOG_NO (Sales Part) */
            CustomerPartNo    nvarchar(100)  NULL,       /* IFS CUSTOMER_PART_NO = the CUSTOMER code */
            CustomerUnitMeas  nvarchar(40)   NULL,       /* CUSTOMER_UNIT_MEAS */
            ConvFactor        decimal(24,10) NULL,
            InvertedConvFactor decimal(24,10) NULL,
            Description       nvarchar(800)  NULL,
            IsPresentInIfs    bit            NOT NULL CONSTRAINT DF_IFS_FVN_SPCR_Present DEFAULT (1),
            SourceRowKey      nvarchar(200)  NULL,
            SourceObjVersion  nvarchar(56)   NULL,
            SourceHash        varbinary(32)  NULL,
            SourcePayloadJson nvarchar(max)  NULL,
            LastSeenBatchId   bigint         NULL,
            SyncedAtUtc       datetime2(3)   NOT NULL CONSTRAINT DF_IFS_FVN_SPCR_Synced DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_IFS_FVN_SalesPartCrossReference PRIMARY KEY (SiteCode, CustomerNo, CatalogNo)
        );
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'IFS.FVN_SalesPartCrossReference') AND name = N'IX_IFS_FVN_SPCR_CustomerPart')
        CREATE INDEX IX_IFS_FVN_SPCR_CustomerPart ON IFS.FVN_SalesPartCrossReference (SiteCode, CustomerNo, CustomerPartNo);

    /* ---------------------------------------------------------------- 2. batch counts and staging check */
    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'SalesPartRows') IS NULL
        EXEC(N'ALTER TABLE IFS.FVN_SyncBatch ADD SalesPartRows int NOT NULL CONSTRAINT DF_IFS_FVN_SyncBatch_SalesPartRows DEFAULT (0);');
    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'SalesPartCrossRefRows') IS NULL
        EXEC(N'ALTER TABLE IFS.FVN_SyncBatch ADD SalesPartCrossRefRows int NOT NULL CONSTRAINT DF_IFS_FVN_SyncBatch_SPCRRows DEFAULT (0);');

    IF EXISTS (SELECT 1 FROM sys.check_constraints
               WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow') AND name = N'CK_IFS_Stage_Entity')
        ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;
    ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
        (EntityName IN ('PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
                        'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION','CUSTOMER',
                        'SALES_PART','SALES_PART_CROSS_REF'));

    /* ---------------------------------------------------------------- 3. apply procedure */
    IF OBJECT_ID(N'IFS.usp_ApplySalesPartBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplySalesPartBatch;
    EXEC(N'
    CREATE PROCEDURE IFS.usp_ApplySalesPartBatch
        @SyncBatchId bigint
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        BEGIN TRY
            BEGIN TRANSACTION;

            DECLARE @Lock int;
            EXEC @Lock = sys.sp_getapplock @Resource = ''IFS_SALES_PART_SYNC'', @LockMode = ''Exclusive'',
                @LockOwner = ''Transaction'', @LockTimeout = 0;
            IF @Lock < 0 THROW 57810, ''Another sales part synchronization is already applying.'', 1;

            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SyncBatch WITH (UPDLOCK, HOLDLOCK)
                           WHERE SyncBatchId = @SyncBatchId AND Status IN (''STAGED'', ''APPLIED''))
                THROW 57811, ''Sync batch must be STAGED (or already APPLIED) before sales part apply.'', 1;

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART''
                       GROUP BY SiteCode, PartNo HAVING COUNT(*) > 1)
                THROW 57812, ''Duplicate (CONTRACT, CATALOG_NO) found in SALES_PART staging.'', 1;
            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF''
                       GROUP BY SiteCode, AlternativeNo, PartNo HAVING COUNT(*) > 1)
                THROW 57813, ''Duplicate (CONTRACT, CUSTOMER_NO, CATALOG_NO) found in SALES_PART_CROSS_REF staging.'', 1;
            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF'' AND NULLIF(LTRIM(RTRIM(AlternativeNo)), N'''') IS NULL)
                THROW 57814, ''SALES_PART_CROSS_REF row without CUSTOMER_NO.'', 1;

            /* IFS column names differ slightly between versions: plain and *_DB variants are both read; absent keys give NULL. */
            MERGE IFS.FVN_SalesPart AS t
            USING (SELECT s.SiteCode, s.PartNo AS CatalogNo,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.PART_NO''), 100) AS InventoryPartNo,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.CATALOG_DESC''), JSON_VALUE(s.PayloadJson, ''$.DESCRIPTION'')), 800) AS Description,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.SALES_UNIT_MEAS''), 40) AS SalesUnitMeas,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.PRICE_UNIT_MEAS''), 40) AS PriceUnitMeas,
                          TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.CONV_FACTOR'')) AS ConvFactor,
                          TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.INVERTED_CONV_FACTOR'')) AS InvertedConvFactor,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.CATALOG_TYPE_DB''), JSON_VALUE(s.PayloadJson, ''$.CATALOG_TYPE'')), 40) AS CatalogType,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.ACTIVEIND_DB''), JSON_VALUE(s.PayloadJson, ''$.ACTIVEIND'')), 40) AS ActivePart,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.SALES_PART_STATUS_DB''), JSON_VALUE(s.PayloadJson, ''$.SALES_PART_STATUS'')), 40) AS SalesPartStatus,
                          s.SourceRowKey, s.SourceObjVersion, s.SourceHash, s.PayloadJson
                   FROM IFS.FVN_SyncStageRow s
                   WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''SALES_PART'') AS src
               ON t.SiteCode = src.SiteCode AND t.CatalogNo = src.CatalogNo
            WHEN MATCHED THEN UPDATE SET
                InventoryPartNo = src.InventoryPartNo, Description = src.Description, SalesUnitMeas = src.SalesUnitMeas,
                PriceUnitMeas = src.PriceUnitMeas, ConvFactor = src.ConvFactor, InvertedConvFactor = src.InvertedConvFactor,
                CatalogType = src.CatalogType, ActivePart = src.ActivePart, SalesPartStatus = src.SalesPartStatus,
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.PayloadJson, LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, CatalogNo, InventoryPartNo, Description, SalesUnitMeas, PriceUnitMeas, ConvFactor, InvertedConvFactor,
                 CatalogType, ActivePart, SalesPartStatus, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.CatalogNo, src.InventoryPartNo, src.Description, src.SalesUnitMeas, src.PriceUnitMeas, src.ConvFactor,
                        src.InvertedConvFactor, src.CatalogType, src.ActivePart, src.SalesPartStatus, 1, src.SourceRowKey,
                        src.SourceObjVersion, src.SourceHash, src.PayloadJson, @SyncBatchId);

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART'')
                UPDATE IFS.FVN_SalesPart SET IsPresentInIfs = 0
                WHERE ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;

            MERGE IFS.FVN_SalesPartCrossReference AS t
            USING (SELECT s.SiteCode, s.AlternativeNo AS CustomerNo, s.PartNo AS CatalogNo,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_PART_NO''), 100) AS CustomerPartNo,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_UNIT_MEAS''), 40) AS CustomerUnitMeas,
                          TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.CONV_FACTOR'')) AS ConvFactor,
                          TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.INVERTED_CONV_FACTOR'')) AS InvertedConvFactor,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.DESCRIPTION''), JSON_VALUE(s.PayloadJson, ''$.CATALOG_DESC'')), 800) AS Description,
                          s.SourceRowKey, s.SourceObjVersion, s.SourceHash, s.PayloadJson
                   FROM IFS.FVN_SyncStageRow s
                   WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''SALES_PART_CROSS_REF'') AS src
               ON t.SiteCode = src.SiteCode AND t.CustomerNo = src.CustomerNo AND t.CatalogNo = src.CatalogNo
            WHEN MATCHED THEN UPDATE SET
                CustomerPartNo = src.CustomerPartNo, CustomerUnitMeas = src.CustomerUnitMeas, ConvFactor = src.ConvFactor,
                InvertedConvFactor = src.InvertedConvFactor, Description = src.Description,
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.PayloadJson, LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, CustomerNo, CatalogNo, CustomerPartNo, CustomerUnitMeas, ConvFactor, InvertedConvFactor, Description,
                 IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.CustomerNo, src.CatalogNo, src.CustomerPartNo, src.CustomerUnitMeas, src.ConvFactor,
                        src.InvertedConvFactor, src.Description, 1, src.SourceRowKey, src.SourceObjVersion, src.SourceHash,
                        src.PayloadJson, @SyncBatchId);

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF'')
                UPDATE IFS.FVN_SalesPartCrossReference SET IsPresentInIfs = 0
                WHERE ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('097', N'IFS SALES_PART and SALES_PART_CROSS_REF sync, customer part resolver');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* ---------------------------------------------------------------- 4. resolver and status views (re-runnable) */
IF OBJECT_ID(N'MES.fn_FVN_ResolveCustomerPart', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_ResolveCustomerPart;
GO
CREATE FUNCTION MES.fn_FVN_ResolveCustomerPart
(
    @SiteCode       nvarchar(30),
    @CustomerNo     nvarchar(30),
    @CustomerPartNo nvarchar(100)
)
RETURNS TABLE
AS
RETURN
(
    /* Customer code -> Sales Part -> Inventory (factory) part. One row per candidate plus the status of the whole lookup:
       UNIQUE = exactly one active candidate; AMBIGUOUS = several (the caller must choose, never TOP 1); NOT_FOUND = none (one row, NULL codes). */
    WITH c AS
    (
        SELECT x.CatalogNo, sp.InventoryPartNo, x.CustomerPartNo, x.CustomerUnitMeas,
               x.ConvFactor AS CustomerConvFactor, sp.ConvFactor AS SalesConvFactor, sp.SalesUnitMeas,
               CONVERT(bit, CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END) AS InventoryPartExists
        FROM IFS.FVN_SalesPartCrossReference AS x
        JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
        LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
        WHERE x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo AND x.CustomerPartNo = @CustomerPartNo AND x.IsPresentInIfs = 1
    ),
    n AS (SELECT COUNT(*) AS Cnt FROM c)
    SELECT CASE n.Cnt WHEN 0 THEN 'NOT_FOUND' WHEN 1 THEN 'UNIQUE' ELSE 'AMBIGUOUS' END AS ResolveStatus,
           c.CatalogNo, c.InventoryPartNo, c.CustomerPartNo, c.CustomerUnitMeas, c.CustomerConvFactor,
           c.SalesUnitMeas, c.SalesConvFactor, c.InventoryPartExists
    FROM n
    LEFT JOIN c ON 1 = 1
);
GO

IF OBJECT_ID(N'MES.vw_FVN_SalesPartStatus', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_SalesPartStatus;
GO
CREATE VIEW MES.vw_FVN_SalesPartStatus
AS
/* Every Sales Part: is its Inventory Part present, and how many customer references point to it. */
SELECT sp.SiteCode, sp.CatalogNo, sp.InventoryPartNo, sp.Description, sp.SalesUnitMeas, sp.ConvFactor,
       sp.CatalogType, sp.ActivePart, sp.IsPresentInIfs,
       CONVERT(bit, CASE WHEN ip.PartNo IS NULL THEN 0 ELSE 1 END) AS InventoryPartExists,
       CONVERT(bit, CASE WHEN sp.InventoryPartNo = sp.CatalogNo THEN 1 ELSE 0 END) AS SameCodeAsInventory,
       (SELECT COUNT(*) FROM IFS.FVN_SalesPartCrossReference x
         WHERE x.SiteCode = sp.SiteCode AND x.CatalogNo = sp.CatalogNo AND x.IsPresentInIfs = 1) AS CustomerRefCount,
       CASE WHEN sp.IsPresentInIfs = 0 THEN 'IFS_REMOVED'
            WHEN sp.InventoryPartNo IS NULL THEN 'NO_INVENTORY_LINK'
            WHEN ip.PartNo IS NULL THEN 'INVENTORY_PART_NOT_SYNCED'
            ELSE 'OK' END AS CheckStatus,
       sp.SyncedAtUtc
FROM IFS.FVN_SalesPart AS sp
LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo;
GO

IF OBJECT_ID(N'MES.vw_FVN_CustomerPartResolve', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerPartResolve;
GO
CREATE VIEW MES.vw_FVN_CustomerPartResolve
AS
/* Every active cross reference with its resolution. ResolveStatus: UNIQUE / AMBIGUOUS (the same customer code on several Sales Parts)
   / NO_SALES_PART / NO_INVENTORY_PART. Problems are what the user has to look at. */
SELECT x.SiteCode, x.CustomerNo, x.CustomerPartNo, x.CatalogNo, sp.InventoryPartNo,
       x.CustomerUnitMeas, x.ConvFactor AS CustomerConvFactor, sp.SalesUnitMeas, sp.ConvFactor AS SalesConvFactor,
       CASE WHEN sp.CatalogNo IS NULL THEN 'NO_SALES_PART'
            WHEN ip.PartNo IS NULL THEN 'NO_INVENTORY_PART'
            WHEN COUNT(*) OVER (PARTITION BY x.SiteCode, x.CustomerNo, x.CustomerPartNo) > 1 THEN 'AMBIGUOUS'
            ELSE 'UNIQUE' END AS ResolveStatus,
       x.SyncedAtUtc
FROM IFS.FVN_SalesPartCrossReference AS x
LEFT JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
WHERE x.IsPresentInIfs = 1;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097';
GO
