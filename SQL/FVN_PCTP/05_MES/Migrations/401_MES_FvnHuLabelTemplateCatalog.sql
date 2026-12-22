/* 401 - Site/category/version scoped registry for HU v3 JSON definitions. Does not change the existing PackagingSpec rows or print layout catalog. */
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 68110,N'MES.FVN_SchemaMigration is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='400')
    THROW 68111,N'Migration 401 requires verified migration 400.',1;
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_QrV3Json',N'FN') IS NULL
    THROW 68112,N'Live FVN v3 QR validator functions are required.',1;
GO
IF OBJECT_ID(N'MES.FVN_HuLabelTemplate',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HuLabelTemplate
    (
        TemplateId       bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_HuLabelTemplate PRIMARY KEY,
        SiteCode         nvarchar(30) NOT NULL,
        TemplateCode     nvarchar(80) NOT NULL,
        TemplateName     nvarchar(160) NOT NULL,
        LabelCategory    varchar(10) NOT NULL,
        TemplateVersion  nvarchar(40) NOT NULL,
        DefinitionJson   nvarchar(max) NOT NULL,
        TemplateStatus   varchar(10) NOT NULL CONSTRAINT DF_FVN_HuLabelTemplate_Status DEFAULT('DRAFT'),
        IsDefault        bit NOT NULL CONSTRAINT DF_FVN_HuLabelTemplate_Default DEFAULT(0),
        EffectiveFromUtc datetime2(3) NOT NULL,
        EffectiveToUtc   datetime2(3) NULL,
        CreatedBy        nvarchar(128) NOT NULL,
        CreatedAtUtc     datetime2(3) NOT NULL CONSTRAINT DF_FVN_HuLabelTemplate_Created DEFAULT(SYSUTCDATETIME()),
        UpdatedBy        nvarchar(128) NULL,
        UpdatedAtUtc     datetime2(3) NULL,
        CONSTRAINT UQ_FVN_HuLabelTemplate_Version UNIQUE(SiteCode,LabelCategory,TemplateCode,TemplateVersion),
        CONSTRAINT FK_FVN_HuLabelTemplate_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_HuLabelTemplate_Category CHECK(LabelCategory IN('COMPONENT','WIP','FG')),
        CONSTRAINT CK_FVN_HuLabelTemplate_Status CHECK(TemplateStatus IN('DRAFT','ACTIVE','INACTIVE')),
        CONSTRAINT CK_FVN_HuLabelTemplate_Json CHECK(ISJSON(DefinitionJson)=1),
        CONSTRAINT CK_FVN_HuLabelTemplate_Dates CHECK(EffectiveToUtc IS NULL OR EffectiveToUtc>EffectiveFromUtc),
        CONSTRAINT CK_FVN_HuLabelTemplate_Default CHECK(IsDefault=0 OR TemplateStatus='ACTIVE')
    );
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HuLabelTemplate') AND name=N'UX_FVN_HuLabelTemplate_ActiveDefault')
    CREATE UNIQUE INDEX UX_FVN_HuLabelTemplate_ActiveDefault
        ON MES.FVN_HuLabelTemplate(SiteCode,LabelCategory) WHERE TemplateStatus='ACTIVE' AND IsDefault=1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HuLabelTemplate') AND name=N'IX_FVN_HuLabelTemplate_List')
    CREATE INDEX IX_FVN_HuLabelTemplate_List
        ON MES.FVN_HuLabelTemplate(SiteCode,LabelCategory,TemplateStatus,TemplateCode,TemplateVersion DESC)
        INCLUDE(TemplateName,IsDefault,EffectiveFromUtc,EffectiveToUtc);
GO
IF OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Upsert',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HuLabelTemplate_Upsert AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HuLabelTemplate_Upsert
    @TemplateId bigint=NULL,@SiteCode nvarchar(30),@TemplateCode nvarchar(80),@TemplateName nvarchar(160),
    @LabelCategory varchar(10),@TemplateVersion nvarchar(40),@DefinitionJson nvarchar(max),
    @EffectiveFromUtc datetime2(3)=NULL,@EffectiveToUtc datetime2(3)=NULL,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    IF @LabelCategory NOT IN('COMPONENT','WIP','FG') THROW 68113,N'LabelCategory must be COMPONENT, WIP, or FG.',1;
    IF ISJSON(@DefinitionJson)<>1 THROW 68114,N'DefinitionJson must be a valid JSON object.',1;
    IF NULLIF(LTRIM(RTRIM(@TemplateCode)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@TemplateName)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@TemplateVersion)),N'') IS NULL THROW 68115,N'Template code, name and version are required.',1;
    IF @EffectiveToUtc IS NOT NULL AND @EffectiveToUtc<=ISNULL(@EffectiveFromUtc,SYSUTCDATETIME())
        THROW 68116,N'EffectiveToUtc must be later than EffectiveFromUtc.',1;
    IF @TemplateId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@TemplateId AND TemplateStatus='DRAFT')
        THROW 68117,N'Only a DRAFT template can be edited; create a new version for ACTIVE/INACTIVE templates.',1;

    IF @TemplateId IS NULL
    BEGIN
        INSERT MES.FVN_HuLabelTemplate(SiteCode,TemplateCode,TemplateName,LabelCategory,TemplateVersion,DefinitionJson,
            TemplateStatus,IsDefault,EffectiveFromUtc,EffectiveToUtc,CreatedBy)
        VALUES(@SiteCode,@TemplateCode,@TemplateName,@LabelCategory,@TemplateVersion,@DefinitionJson,
            'DRAFT',0,ISNULL(@EffectiveFromUtc,SYSUTCDATETIME()),@EffectiveToUtc,@ActorCode);
        SET @TemplateId=SCOPE_IDENTITY();
    END
    ELSE
    BEGIN
        UPDATE MES.FVN_HuLabelTemplate SET TemplateName=@TemplateName,DefinitionJson=@DefinitionJson,
            EffectiveFromUtc=ISNULL(@EffectiveFromUtc,SYSUTCDATETIME()),EffectiveToUtc=@EffectiveToUtc,
            UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
        WHERE TemplateId=@TemplateId AND TemplateStatus='DRAFT';
    END
    SELECT * FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@TemplateId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Activate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HuLabelTemplate_Activate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HuLabelTemplate_Activate @TemplateId bigint,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE MES.FVN_HuLabelTemplate SET TemplateStatus='ACTIVE',UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE TemplateId=@TemplateId AND TemplateStatus='DRAFT';
    IF @@ROWCOUNT=0 THROW 68118,N'Only a DRAFT template can be activated.',1;
    SELECT * FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@TemplateId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_SetDefault',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HuLabelTemplate_SetDefault AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HuLabelTemplate_SetDefault @TemplateId bigint,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;
    DECLARE @Site nvarchar(30),@Category varchar(10);
    SELECT @Site=SiteCode,@Category=LabelCategory FROM MES.FVN_HuLabelTemplate WITH(UPDLOCK,HOLDLOCK)
    WHERE TemplateId=@TemplateId AND TemplateStatus='ACTIVE';
    IF @Site IS NULL BEGIN ROLLBACK; THROW 68119,N'Only an ACTIVE template can be the default.',1; END;
    UPDATE MES.FVN_HuLabelTemplate SET IsDefault=0,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE SiteCode=@Site AND LabelCategory=@Category AND IsDefault=1;
    UPDATE MES.FVN_HuLabelTemplate SET IsDefault=1,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE TemplateId=@TemplateId AND TemplateStatus='ACTIVE';
    COMMIT;
    SELECT * FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@TemplateId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Deactivate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HuLabelTemplate_Deactivate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HuLabelTemplate_Deactivate @TemplateId bigint,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE MES.FVN_HuLabelTemplate SET TemplateStatus='INACTIVE',IsDefault=0,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE TemplateId=@TemplateId AND TemplateStatus<>'INACTIVE';
    IF @@ROWCOUNT=0 THROW 68120,N'Template was not found or is already INACTIVE.',1;
    SELECT * FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@TemplateId;
END;
GO
IF OBJECT_ID(N'MES.FVN_HuLabelTemplate',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Upsert',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Activate',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_SetDefault',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HuLabelTemplate_Deactivate',N'P') IS NULL
    THROW 68121,N'HU template registry postcheck failed.',1;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT SELECT ON OBJECT::MES.FVN_HuLabelTemplate TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HuLabelTemplate_Upsert TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HuLabelTemplate_Activate TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HuLabelTemplate_SetDefault TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HuLabelTemplate_Deactivate TO MES_Operator;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='401')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('401',N'Site/category/version HU v3 JSON template catalog');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='401';
GO
