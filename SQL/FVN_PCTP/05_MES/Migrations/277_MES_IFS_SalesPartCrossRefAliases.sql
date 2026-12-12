/*
    Migration 277: preserve every IFS SALES_PART_CROSS_REFERENCE customer alias.
    Target: FVN_PCTP / SQL Server 2016 (compatibility 130).

    The legacy parent table keeps its three-column key because migration 100 adds
    FK_FVN_LUU_CrossRef against (SiteCode, CustomerNo, CatalogNo).
    Exact IFS rows live in the alias table with the additional CustomerPartNo key.
    The parent CustomerPartNo is NULL when the pair has multiple aliases; it is
    never populated by arbitrarily choosing one source row.

    Apply after migration 276. Safe to rerun. No delivery rows are deleted.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58270, 'Migration 277 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL
    THROW 58271, 'IFS Sales Part / Sync objects from migration 097 are required.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '277')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'IFS.FVN_SalesPartCrossReferenceAlias', N'U') IS NULL
    BEGIN
        CREATE TABLE IFS.FVN_SalesPartCrossReferenceAlias
        (
            SiteCode           nvarchar(30)  NOT NULL,
            CustomerNo         nvarchar(30)  NOT NULL,
            CatalogNo          nvarchar(100) NOT NULL,
            CustomerPartNo     nvarchar(100) NOT NULL,
            CustomerUnitMeas   nvarchar(40)  NULL,
            ConvFactor         decimal(24,10) NULL,
            InvertedConvFactor decimal(24,10) NULL,
            Description        nvarchar(800) NULL,
            IsPresentInIfs     bit NOT NULL CONSTRAINT DF_IFS_FVN_SPCRAlias_Present DEFAULT (1),
            SourceRowKey       nvarchar(200) NULL,
            SourceObjVersion   nvarchar(56) NULL,
            SourceHash         varbinary(32) NULL,
            SourcePayloadJson  nvarchar(max) NULL,
            LastSeenBatchId    bigint NULL,
            SyncedAtUtc        datetime2(3) NOT NULL CONSTRAINT DF_IFS_FVN_SPCRAlias_Synced DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_IFS_FVN_SPCRAlias PRIMARY KEY (SiteCode, CustomerNo, CatalogNo, CustomerPartNo),
            CONSTRAINT FK_IFS_SPCRAlias_Parent FOREIGN KEY (SiteCode, CustomerNo, CatalogNo)
                REFERENCES IFS.FVN_SalesPartCrossReference (SiteCode, CustomerNo, CatalogNo)
        );
    END;

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'IFS.FVN_SalesPartCrossReferenceAlias') AND name = N'IX_IFS_FVN_SPCRAlias_CustomerPart')
        CREATE INDEX IX_IFS_FVN_SPCRAlias_CustomerPart
            ON IFS.FVN_SalesPartCrossReferenceAlias (SiteCode, CustomerNo, CustomerPartNo, IsPresentInIfs)
            INCLUDE (CatalogNo);

    /* Backfill every alias currently represented by the legacy parent row. */
    INSERT IFS.FVN_SalesPartCrossReferenceAlias
        (SiteCode, CustomerNo, CatalogNo, CustomerPartNo, CustomerUnitMeas, ConvFactor, InvertedConvFactor,
         Description, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson,
         LastSeenBatchId, SyncedAtUtc)
    SELECT p.SiteCode, p.CustomerNo, p.CatalogNo, LTRIM(RTRIM(p.CustomerPartNo)), p.CustomerUnitMeas,
           p.ConvFactor, p.InvertedConvFactor, p.Description, p.IsPresentInIfs, p.SourceRowKey,
           p.SourceObjVersion, p.SourceHash, p.SourcePayloadJson, p.LastSeenBatchId, p.SyncedAtUtc
    FROM IFS.FVN_SalesPartCrossReference AS p
    WHERE NULLIF(LTRIM(RTRIM(p.CustomerPartNo)), N'') IS NOT NULL
      AND NOT EXISTS
      (
          SELECT 1 FROM IFS.FVN_SalesPartCrossReferenceAlias AS a
          WHERE a.SiteCode = p.SiteCode AND a.CustomerNo = p.CustomerNo
            AND a.CatalogNo = p.CatalogNo AND a.CustomerPartNo = LTRIM(RTRIM(p.CustomerPartNo))
      );

    IF OBJECT_ID(N'IFS.usp_ApplySalesPartBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplySalesPartBatch;

    EXEC(N'
    CREATE PROCEDURE IFS.usp_ApplySalesPartBatch
        @SyncBatchId bigint
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;
        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @Lock int;
            EXEC @Lock = sys.sp_getapplock @Resource = ''IFS_SALES_PART_SYNC'', @LockMode = ''Exclusive'',
                @LockOwner = ''Transaction'', @LockTimeout = 0;
            IF @Lock < 0 THROW 58272, ''Another sales part synchronization is already applying.'', 1;

            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SyncBatch WITH (UPDLOCK, HOLDLOCK)
                           WHERE SyncBatchId = @SyncBatchId AND Status IN (''STAGED'', ''APPLIED''))
                THROW 58273, ''Sync batch must be STAGED (or already APPLIED) before sales part apply.'', 1;

            IF EXISTS
            (
                SELECT 1 FROM IFS.FVN_SyncStageRow
                WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART''
                GROUP BY SiteCode, PartNo HAVING COUNT(*) > 1
            )
                THROW 58274, ''Duplicate (CONTRACT, CATALOG_NO) found in SALES_PART staging.'', 1;

            IF EXISTS
            (
                SELECT 1 FROM IFS.FVN_SyncStageRow
                WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF''
                GROUP BY SiteCode, AlternativeNo, PartNo,
                         LTRIM(RTRIM(JSON_VALUE(PayloadJson, ''$.CUSTOMER_PART_NO'')))
                HAVING COUNT(*) > 1
            )
                THROW 58275, ''Duplicate (CONTRACT, CUSTOMER_NO, CATALOG_NO, CUSTOMER_PART_NO) found in Cross Reference staging.'', 1;

            IF EXISTS
            (
                SELECT 1 FROM IFS.FVN_SyncStageRow
                WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF''
                  AND (NULLIF(LTRIM(RTRIM(AlternativeNo)), N'''') IS NULL
                       OR NULLIF(LTRIM(RTRIM(PartNo)), N'''') IS NULL
                       OR NULLIF(LTRIM(RTRIM(JSON_VALUE(PayloadJson, ''$.CUSTOMER_PART_NO''))), N'''') IS NULL)
            )
                THROW 58276, ''Cross Reference row is missing CUSTOMER_NO, CATALOG_NO or CUSTOMER_PART_NO.'', 1;

            MERGE IFS.FVN_SalesPart AS t
            USING
            (
                SELECT s.SiteCode, s.PartNo AS CatalogNo,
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
                FROM IFS.FVN_SyncStageRow AS s
                WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''SALES_PART''
            ) AS src
              ON t.SiteCode = src.SiteCode AND t.CatalogNo = src.CatalogNo
            WHEN MATCHED THEN UPDATE SET
                InventoryPartNo = src.InventoryPartNo, Description = src.Description, SalesUnitMeas = src.SalesUnitMeas,
                PriceUnitMeas = src.PriceUnitMeas, ConvFactor = src.ConvFactor, InvertedConvFactor = src.InvertedConvFactor,
                CatalogType = src.CatalogType, ActivePart = src.ActivePart, SalesPartStatus = src.SalesPartStatus,
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.PayloadJson,
                LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, CatalogNo, InventoryPartNo, Description, SalesUnitMeas, PriceUnitMeas, ConvFactor, InvertedConvFactor,
                 CatalogType, ActivePart, SalesPartStatus, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.CatalogNo, src.InventoryPartNo, src.Description, src.SalesUnitMeas, src.PriceUnitMeas,
                        src.ConvFactor, src.InvertedConvFactor, src.CatalogType, src.ActivePart, src.SalesPartStatus, 1,
                        src.SourceRowKey, src.SourceObjVersion, src.SourceHash, src.PayloadJson, @SyncBatchId);

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART'')
                UPDATE IFS.FVN_SalesPart SET IsPresentInIfs = 0
                WHERE SiteCode IN
                    (SELECT DISTINCT SiteCode FROM IFS.FVN_SyncStageRow
                     WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART'')
                  AND ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;

            /* Parent row remains unique on the legacy three-column FK key.
               It carries an alias only when exactly one exists; otherwise it carries NULL. */
            MERGE IFS.FVN_SalesPartCrossReference AS t
            USING
            (
                SELECT s.SiteCode, s.AlternativeNo AS CustomerNo, s.PartNo AS CatalogNo,
                       CASE WHEN COUNT(*) = 1 THEN MAX(LTRIM(RTRIM(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_PART_NO'')))) ELSE NULL END AS CustomerPartNo,
                       CASE WHEN COUNT(*) = 1 THEN MAX(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_UNIT_MEAS'')) ELSE NULL END AS CustomerUnitMeas,
                       CASE WHEN COUNT(*) = 1 THEN MAX(TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.CONV_FACTOR''))) ELSE NULL END AS ConvFactor,
                       CASE WHEN COUNT(*) = 1 THEN MAX(TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.INVERTED_CONV_FACTOR''))) ELSE NULL END AS InvertedConvFactor,
                       CASE WHEN COUNT(*) = 1 THEN MAX(COALESCE(JSON_VALUE(s.PayloadJson, ''$.DESCRIPTION''), JSON_VALUE(s.PayloadJson, ''$.CATALOG_DESC''))) ELSE NULL END AS Description,
                       CASE WHEN COUNT(*) = 1 THEN MAX(s.SourceRowKey) ELSE NULL END AS SourceRowKey,
                       CASE WHEN COUNT(*) = 1 THEN MAX(s.SourceObjVersion) ELSE NULL END AS SourceObjVersion,
                       CASE WHEN COUNT(*) = 1 THEN CONVERT(varbinary(32), MAX(CONVERT(varchar(64), s.SourceHash, 2)), 2) ELSE NULL END AS SourceHash,
                       CASE WHEN COUNT(*) = 1 THEN MAX(s.PayloadJson) ELSE NULL END AS SourcePayloadJson
                FROM IFS.FVN_SyncStageRow AS s
                WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''SALES_PART_CROSS_REF''
                GROUP BY s.SiteCode, s.AlternativeNo, s.PartNo
            ) AS src
              ON t.SiteCode = src.SiteCode AND t.CustomerNo = src.CustomerNo AND t.CatalogNo = src.CatalogNo
            WHEN MATCHED THEN UPDATE SET
                CustomerPartNo = src.CustomerPartNo, CustomerUnitMeas = src.CustomerUnitMeas,
                ConvFactor = src.ConvFactor, InvertedConvFactor = src.InvertedConvFactor, Description = src.Description,
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.SourcePayloadJson,
                LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, CustomerNo, CatalogNo, CustomerPartNo, CustomerUnitMeas, ConvFactor, InvertedConvFactor,
                 Description, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.CustomerNo, src.CatalogNo, src.CustomerPartNo, src.CustomerUnitMeas,
                        src.ConvFactor, src.InvertedConvFactor, src.Description, 1, src.SourceRowKey,
                        src.SourceObjVersion, src.SourceHash, src.SourcePayloadJson, @SyncBatchId);

            MERGE IFS.FVN_SalesPartCrossReferenceAlias AS t
            USING
            (
                SELECT s.SiteCode, s.AlternativeNo AS CustomerNo, s.PartNo AS CatalogNo,
                       LTRIM(RTRIM(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_PART_NO''))) AS CustomerPartNo,
                       LEFT(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_UNIT_MEAS''), 40) AS CustomerUnitMeas,
                       TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.CONV_FACTOR'')) AS ConvFactor,
                       TRY_CONVERT(decimal(24,10), JSON_VALUE(s.PayloadJson, ''$.INVERTED_CONV_FACTOR'')) AS InvertedConvFactor,
                       LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.DESCRIPTION''), JSON_VALUE(s.PayloadJson, ''$.CATALOG_DESC'')), 800) AS Description,
                       s.SourceRowKey, s.SourceObjVersion, s.SourceHash, s.PayloadJson
                FROM IFS.FVN_SyncStageRow AS s
                WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''SALES_PART_CROSS_REF''
            ) AS src
              ON t.SiteCode = src.SiteCode AND t.CustomerNo = src.CustomerNo
             AND t.CatalogNo = src.CatalogNo AND t.CustomerPartNo = src.CustomerPartNo
            WHEN MATCHED THEN UPDATE SET
                CustomerUnitMeas = src.CustomerUnitMeas, ConvFactor = src.ConvFactor,
                InvertedConvFactor = src.InvertedConvFactor, Description = src.Description,
                IsPresentInIfs = 1, SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion,
                SourceHash = src.SourceHash, SourcePayloadJson = src.PayloadJson,
                LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, CustomerNo, CatalogNo, CustomerPartNo, CustomerUnitMeas, ConvFactor, InvertedConvFactor,
                 Description, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.SiteCode, src.CustomerNo, src.CatalogNo, src.CustomerPartNo, src.CustomerUnitMeas,
                        src.ConvFactor, src.InvertedConvFactor, src.Description, 1, src.SourceRowKey,
                        src.SourceObjVersion, src.SourceHash, src.PayloadJson, @SyncBatchId);

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF'')
            BEGIN
                UPDATE IFS.FVN_SalesPartCrossReference
                   SET IsPresentInIfs = 0
                 WHERE SiteCode IN
                       (SELECT DISTINCT SiteCode FROM IFS.FVN_SyncStageRow
                        WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF'')
                   AND ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;
                UPDATE IFS.FVN_SalesPartCrossReferenceAlias
                   SET IsPresentInIfs = 0
                 WHERE SiteCode IN
                       (SELECT DISTINCT SiteCode FROM IFS.FVN_SyncStageRow
                        WHERE SyncBatchId = @SyncBatchId AND EntityName = ''SALES_PART_CROSS_REF'')
                   AND ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;
            END;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* Retarget existing read-only modules to the full alias relation.
       Their result contracts stay unchanged; only the source mirror changes. */
    DECLARE @Objects TABLE (ObjectName sysname NOT NULL, ObjectType char(2) NOT NULL);
    INSERT @Objects(ObjectName, ObjectType)
    VALUES
        (N'fn_FVN_ResolveCustomerPart', 'IF'),
        (N'vw_FVN_CustomerPartResolve', 'V'),
        (N'vw_FVN_SalesPartCrossReferenceEffective', 'V'),
        (N'fn_FVN_StockPartOfCustomerPart', 'IF'),
        (N'vw_FVN_StockPartCoverage', 'V'),
        (N'fn_FVN_StockPartCandidates', 'IF'),
        (N'vw_FVN_StockPartVariants', 'V'),
        (N'usp_FVN_SalesPartCrossRefOverride_Set', 'P');

    DECLARE @ObjectName sysname, @ObjectType char(2), @Definition nvarchar(max), @ObjectId int;
    DECLARE module_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName, ObjectType FROM @Objects ORDER BY ObjectName;
    OPEN module_cursor;
    FETCH NEXT FROM module_cursor INTO @ObjectName, @ObjectType;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @ObjectId = OBJECT_ID(N'MES.' + @ObjectName, @ObjectType);
        IF @ObjectId IS NOT NULL
        BEGIN
            SET @Definition = OBJECT_DEFINITION(@ObjectId);
            IF @Definition IS NULL
                THROW 58277, 'Cannot read a dependent Cross Reference module definition.', 1;
            IF CHARINDEX(N'IFS.FVN_SalesPartCrossReference', @Definition) > 0
            BEGIN
                SET @Definition = REPLACE(@Definition, N'IFS.FVN_SalesPartCrossReference', N'IFS.FVN_SalesPartCrossReferenceAlias');
                /* Pair-presence probe must remain on the three-key parent, or each alias multiplies the effective rows. */
                SET @Definition = REPLACE(@Definition,
                    N'LEFT JOIN IFS.FVN_SalesPartCrossReferenceAlias AS pr',
                    N'LEFT JOIN IFS.FVN_SalesPartCrossReference AS pr');
                IF @ObjectType = 'V'
                    SET @Definition = REPLACE(@Definition, N'CREATE VIEW', N'ALTER VIEW');
                ELSE IF @ObjectType = 'P'
                BEGIN
                    SET @Definition = REPLACE(@Definition, N'CREATE PROCEDURE', N'ALTER PROCEDURE');
                    SET @Definition = REPLACE(@Definition, N'CREATE   PROCEDURE', N'ALTER PROCEDURE');
                END
                ELSE
                    SET @Definition = REPLACE(@Definition, N'CREATE FUNCTION', N'ALTER FUNCTION');
                EXEC sp_executesql @Definition;
            END;
        END;
        FETCH NEXT FROM module_cursor INTO @ObjectName, @ObjectType;
    END;
    CLOSE module_cursor;
    DEALLOCATE module_cursor;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('277', N'IFS Cross Reference multi-alias preservation with legacy parent-key compatibility');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local', 'module_cursor') >= -1
    BEGIN
        CLOSE module_cursor;
        DEALLOCATE module_cursor;
    END;
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '277';
GO
