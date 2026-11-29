/*
 Migration 089: synchronize IFSAPP.CUSTOMER_INFO (IFS screen "Customers", datasource tbwCustomerInfoOverview) into FVN_PCTP
 and map each IFS customer to the PCTP delivery profile (CustomerTableConfig / CustomerConfig in C#).

 1. IFS.FVN_Customer                 read-only copy of the IFS customers, key (CustomerNo = IFS CUSTOMER_ID).
                                     Typed columns come from the IFS payload; the whole IFS row is kept in SourcePayloadJson.
 2. IFS.FVN_SyncBatch.CustomerRows, CK_IFS_Stage_Entity accepts 'CUSTOMER'.
 3. IFS.usp_ApplyCustomerBatch       separate apply (IFS.usp_ApplySyncBatch is NOT modified), same pattern as 068 / 084.
 4. MES.FVN_CustomerMap              which IFS customers PCTP works with and which C# delivery profile each one uses
                                     (ConfigKey = key of CustomerTableConfig; NULL = customer known but no delivery profile yet).
 5. MES.vFVN_CustomerSetup           every IFS customer with its map state (also shows map rows whose customer is not in IFS).
 6. MES.usp_FVN_CustomerMap_Save     declares / changes / deactivates the map of one IFS customer (validated).

 Policy (same as production lines): sync NEVER creates or changes a map row by itself. A customer is usable by PCTP screens only
 after it is mapped explicitly. The three customers already hard-coded in CustomerTableConfig are seeded so nothing changes today.
 Apply after migration 088, in FVN_PCTP. SQL Server 2016 SP1+. Oracle remains read-only.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57700, 'Migration 089 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 57701, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '084')
    THROW 57702, 'Migration 084 (IFS inventory location sync) must be applied before 089.', 1;
IF OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
    THROW 57703, 'IFS synchronization objects are missing. Apply migrations 012..037 first.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------------------------------------------------------------- 1. IFS mirror */
    IF OBJECT_ID(N'IFS.FVN_Customer', N'U') IS NULL
        CREATE TABLE IFS.FVN_Customer
        (
            CustomerNo        nvarchar(30)   NOT NULL,   /* IFS CUSTOMER_ID */
            CustomerName      nvarchar(200)  NULL,       /* IFS NAME */
            AssociationNo     nvarchar(40)   NULL,
            DefaultLanguage   nvarchar(40)   NULL,
            Country           nvarchar(80)   NULL,
            CustomerCategory  nvarchar(40)   NULL,
            CreationDate      date           NULL,
            PartyType         nvarchar(40)   NULL,
            CorporateForm     nvarchar(40)   NULL,
            DefaultDomain     nvarchar(10)   NULL,
            IsPresentInIfs    bit            NOT NULL CONSTRAINT DF_IFS_FVN_Customer_Present DEFAULT (1),
            SourceRowKey      nvarchar(200)  NULL,
            SourceObjVersion  nvarchar(56)   NULL,
            SourceHash        varbinary(32)  NULL,
            SourcePayloadJson nvarchar(max)  NULL,
            LastSeenBatchId   bigint         NULL,
            SyncedAtUtc       datetime2(3)   NOT NULL CONSTRAINT DF_IFS_FVN_Customer_Synced DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT PK_IFS_FVN_Customer PRIMARY KEY (CustomerNo)
        );

    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'CustomerRows') IS NULL
        EXEC(N'ALTER TABLE IFS.FVN_SyncBatch ADD CustomerRows int NOT NULL CONSTRAINT DF_IFS_FVN_SyncBatch_CustomerRows DEFAULT (0);');

    IF EXISTS (SELECT 1 FROM sys.check_constraints
               WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow') AND name = N'CK_IFS_Stage_Entity')
        ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;
    ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
        (EntityName IN ('PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
                        'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION','CUSTOMER'));

    /* ---------------------------------------------------------------- 2. apply procedure */
    IF OBJECT_ID(N'IFS.usp_ApplyCustomerBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplyCustomerBatch;
    EXEC(N'
    CREATE PROCEDURE IFS.usp_ApplyCustomerBatch
        @SyncBatchId bigint
    AS
    BEGIN
        SET NOCOUNT ON; SET XACT_ABORT ON;
        BEGIN TRY
            BEGIN TRANSACTION;

            DECLARE @Lock int;
            EXEC @Lock = sys.sp_getapplock @Resource = ''IFS_CUSTOMER_SYNC'', @LockMode = ''Exclusive'',
                @LockOwner = ''Transaction'', @LockTimeout = 0;
            IF @Lock < 0 THROW 57710, ''Another customer synchronization is already applying.'', 1;

            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_SyncBatch WITH (UPDLOCK, HOLDLOCK)
                           WHERE SyncBatchId = @SyncBatchId AND Status IN (''STAGED'', ''APPLIED''))
                THROW 57711, ''Sync batch must be STAGED (or already APPLIED) before customer apply.'', 1;

            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow
                       WHERE SyncBatchId = @SyncBatchId AND EntityName = ''CUSTOMER''
                       GROUP BY PartNo HAVING COUNT(*) > 1)
                THROW 57712, ''Duplicate CUSTOMER_ID found in staging.'', 1;

            /* IFS column names differ slightly between versions: typed *_DB / plain variants are both read. */
            MERGE IFS.FVN_Customer AS t
            USING (SELECT s.PartNo AS CustomerNo,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.NAME''), 200) AS CustomerName,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.ASSOCIATION_NO''), 40) AS AssociationNo,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.DEFAULT_LANGUAGE''), 40) AS DefaultLanguage,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.COUNTRY''), JSON_VALUE(s.PayloadJson, ''$.COUNTRY_DB'')), 80) AS Country,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_CATEGORY''), JSON_VALUE(s.PayloadJson, ''$.CUSTOMER_CATEGORY_DB'')), 40) AS CustomerCategory,
                          TRY_CONVERT(date, JSON_VALUE(s.PayloadJson, ''$.CREATION_DATE'')) AS CreationDate,
                          LEFT(COALESCE(JSON_VALUE(s.PayloadJson, ''$.PARTY_TYPE''), JSON_VALUE(s.PayloadJson, ''$.PARTY_TYPE_DB'')), 40) AS PartyType,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.CORPORATE_FORM''), 40) AS CorporateForm,
                          LEFT(JSON_VALUE(s.PayloadJson, ''$.DEFAULT_DOMAIN''), 10) AS DefaultDomain,
                          s.SourceRowKey, s.SourceObjVersion, s.SourceHash, s.PayloadJson
                   FROM IFS.FVN_SyncStageRow s
                   WHERE s.SyncBatchId = @SyncBatchId AND s.EntityName = ''CUSTOMER'') AS src
               ON t.CustomerNo = src.CustomerNo
            WHEN MATCHED THEN UPDATE SET
                CustomerName = src.CustomerName, AssociationNo = src.AssociationNo, DefaultLanguage = src.DefaultLanguage,
                Country = src.Country, CustomerCategory = src.CustomerCategory, CreationDate = src.CreationDate,
                PartyType = src.PartyType, CorporateForm = src.CorporateForm, DefaultDomain = src.DefaultDomain,
                IsPresentInIfs = 1,
                SourceRowKey = src.SourceRowKey, SourceObjVersion = src.SourceObjVersion, SourceHash = src.SourceHash,
                SourcePayloadJson = src.PayloadJson, LastSeenBatchId = @SyncBatchId, SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (CustomerNo, CustomerName, AssociationNo, DefaultLanguage, Country, CustomerCategory, CreationDate, PartyType,
                 CorporateForm, DefaultDomain, IsPresentInIfs, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson, LastSeenBatchId)
                VALUES (src.CustomerNo, src.CustomerName, src.AssociationNo, src.DefaultLanguage, src.Country, src.CustomerCategory,
                        src.CreationDate, src.PartyType, src.CorporateForm, src.DefaultDomain, 1, src.SourceRowKey,
                        src.SourceObjVersion, src.SourceHash, src.PayloadJson, @SyncBatchId);

            /* A full CUSTOMER read lets us mark vanished customers; rows are never removed (history / map). */
            IF EXISTS (SELECT 1 FROM IFS.FVN_SyncStageRow WHERE SyncBatchId = @SyncBatchId AND EntityName = ''CUSTOMER'')
                UPDATE IFS.FVN_Customer SET IsPresentInIfs = 0
                WHERE ISNULL(LastSeenBatchId, 0) <> @SyncBatchId AND IsPresentInIfs = 1;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');

    /* ---------------------------------------------------------------- 3. customer map */
    IF OBJECT_ID(N'MES.FVN_CustomerMap', N'U') IS NULL
        CREATE TABLE MES.FVN_CustomerMap
        (
            CustomerNo   nvarchar(30)  NOT NULL,   /* IFS CUSTOMER_ID; no FK so a map may precede the first sync (shown as ExistsInIfs = 0) */
            ConfigKey    nvarchar(30)  NULL,       /* key of CustomerTableConfig (C#); NULL = no delivery profile yet */
            ShortName    nvarchar(60)  NULL,       /* display name on PCTP screens; falls back to the IFS name */
            IsActive     bit           NOT NULL CONSTRAINT DF_MES_FVN_CustomerMap_Active DEFAULT (1),
            CreatedBy    nvarchar(100) NOT NULL,
            CreatedAtUtc datetime2(3)  NOT NULL CONSTRAINT DF_MES_FVN_CustomerMap_Created DEFAULT (SYSUTCDATETIME()),
            UpdatedBy    nvarchar(100) NULL,
            UpdatedAtUtc datetime2(3)  NULL,
            CONSTRAINT PK_MES_FVN_CustomerMap PRIMARY KEY (CustomerNo)
        );

    /* Seed the customers already hard-coded in CustomerTableConfig, so behaviour is unchanged. */
    INSERT MES.FVN_CustomerMap (CustomerNo, ConfigKey, ShortName, IsActive, CreatedBy)
    SELECT v.CustomerNo, v.ConfigKey, v.ShortName, 1, N'MIGRATION_089'
    FROM (VALUES (N'100001', N'100001', N'HVN'),
                 (N'100002', N'100002', N'YMVN'),
                 (N'100003', N'100003', N'HONDA TRADING')) AS v (CustomerNo, ConfigKey, ShortName)
    WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_CustomerMap m WHERE m.CustomerNo = v.CustomerNo);

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089')
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('089', N'IFS CUSTOMER sync, customer map and customer setup view');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

CREATE OR ALTER VIEW MES.vFVN_CustomerSetup
AS
/* One row per IFS customer with its PCTP map. Map rows whose IFS customer is gone are listed with ExistsInIfs = 0. */
SELECT c.CustomerNo,
       c.CustomerName,
       COALESCE(NULLIF(m.ShortName, N''), c.CustomerName) AS DisplayName,
       c.Country, c.CustomerCategory, c.AssociationNo, c.CreationDate,
       CONVERT(bit, CASE WHEN c.IsPresentInIfs = 1 THEN 1 ELSE 0 END) AS ExistsInIfs,
       m.ConfigKey,
       CONVERT(bit, CASE WHEN m.CustomerNo IS NULL THEN 0 ELSE 1 END) AS IsMapped,
       CONVERT(bit, ISNULL(m.IsActive, 0)) AS MapIsActive,
       CONVERT(bit, CASE WHEN m.ConfigKey IS NULL THEN 0 ELSE 1 END) AS HasDeliveryProfile,
       c.SyncedAtUtc
FROM IFS.FVN_Customer AS c
LEFT JOIN MES.FVN_CustomerMap AS m ON m.CustomerNo = c.CustomerNo
UNION ALL
SELECT m.CustomerNo, NULL, m.ShortName, NULL, NULL, NULL, NULL,
       CONVERT(bit, 0), m.ConfigKey, CONVERT(bit, 1), CONVERT(bit, m.IsActive),
       CONVERT(bit, CASE WHEN m.ConfigKey IS NULL THEN 0 ELSE 1 END), NULL
FROM MES.FVN_CustomerMap AS m
WHERE NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer AS c WHERE c.CustomerNo = m.CustomerNo);
GO

CREATE OR ALTER PROCEDURE MES.usp_FVN_CustomerMap_Save
    @CustomerNo nvarchar(30),
    @ConfigKey  nvarchar(30) = NULL,
    @ShortName  nvarchar(60) = NULL,
    @IsActive   bit = 1,
    @ActorCode  nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @CustomerNo = LTRIM(RTRIM(ISNULL(@CustomerNo, N'')));
    SET @ConfigKey  = NULLIF(LTRIM(RTRIM(ISNULL(@ConfigKey, N''))), N'');
    SET @ShortName  = NULLIF(LTRIM(RTRIM(ISNULL(@ShortName, N''))), N'');
    SET @IsActive   = ISNULL(@IsActive, 1);
    IF @CustomerNo = N'' THROW 57720, 'CustomerNo is required.', 1;
    IF NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode, N''))), N'') IS NULL THROW 57721, 'ActorCode is required.', 1;

    IF @IsActive = 1 AND NOT EXISTS (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo = @CustomerNo AND IsPresentInIfs = 1)
        THROW 57722, 'Khách hàng này chưa có trong IFS.FVN_Customer. Đồng bộ CUSTOMER từ IFS trước.', 1;
    /* One delivery profile belongs to exactly one customer. */
    IF @ConfigKey IS NOT NULL AND @IsActive = 1
       AND EXISTS (SELECT 1 FROM MES.FVN_CustomerMap WHERE ConfigKey = @ConfigKey AND IsActive = 1 AND CustomerNo <> @CustomerNo)
        THROW 57723, 'Delivery profile này đang được gán cho khách hàng khác.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE MES.FVN_CustomerMap WITH (UPDLOCK, HOLDLOCK)
           SET ConfigKey = @ConfigKey, ShortName = @ShortName, IsActive = @IsActive,
               UpdatedBy = @ActorCode, UpdatedAtUtc = SYSUTCDATETIME()
         WHERE CustomerNo = @CustomerNo;
        IF @@ROWCOUNT = 0
            INSERT MES.FVN_CustomerMap (CustomerNo, ConfigKey, ShortName, IsActive, CreatedBy)
            VALUES (@CustomerNo, @ConfigKey, @ShortName, @IsActive, @ActorCode);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '089';
GO
