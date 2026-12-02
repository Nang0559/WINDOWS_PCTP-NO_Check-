/*
 Migration 155: product LOT marking + container/handling-unit QR.
 Internal LotNo (20 chars) and MaterialLotId remain canonical inventory/genealogy keys.
 Each packed box has its own HandlingUnitId/QR and is linked to one MaterialLotId;
 one production LOT can be split across multiple boxes.
 Apply after migration 154. SQL Server 2016+.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 55550,N'Migration 155 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='154')
    THROW 55551,N'Apply corrected migration 154 first.',1;
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
    THROW 55552,N'MES.FVN_MaterialLot is required.',1;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HandlingUnit
    (
        HandlingUnitId bigint IDENTITY(1,1) NOT NULL,
        HandlingUnitUid uniqueidentifier NOT NULL
            CONSTRAINT DF_FVN_HandlingUnit_Uid DEFAULT NEWSEQUENTIALID(),
        SiteCode nvarchar(30) NOT NULL,
        ContainerCode nvarchar(80) NOT NULL,
        QrPayload nvarchar(120) NOT NULL,
        HandlingUnitType varchar(16) NOT NULL
            CONSTRAINT DF_FVN_HandlingUnit_Type DEFAULT('BOX'),
        HandlingUnitStatus varchar(16) NOT NULL
            CONSTRAINT DF_FVN_HandlingUnit_Status DEFAULT('OPEN'),
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HandlingUnit_CreatedAt DEFAULT SYSUTCDATETIME(),
        SealedBy nvarchar(128) NULL,
        SealedAtUtc datetime2(3) NULL,
        ShippedAtUtc datetime2(3) NULL,
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_HandlingUnit PRIMARY KEY(HandlingUnitId),
        CONSTRAINT UQ_FVN_HandlingUnit_Uid UNIQUE(HandlingUnitUid),
        CONSTRAINT UQ_FVN_HandlingUnit_SiteCode UNIQUE(SiteCode,ContainerCode),
        CONSTRAINT UQ_FVN_HandlingUnit_Qr UNIQUE(QrPayload),
        CONSTRAINT FK_FVN_HandlingUnit_Site FOREIGN KEY(SiteCode)
            REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_HandlingUnit_Type CHECK(HandlingUnitType IN('BOX','PALLET','RETURNABLE')),
        CONSTRAINT CK_FVN_HandlingUnit_Status CHECK(HandlingUnitStatus IN('OPEN','SEALED','SHIPPED','VOID'))
    );
END;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HandlingUnitContent
    (
        HandlingUnitContentId bigint IDENTITY(1,1) NOT NULL,
        HandlingUnitId bigint NOT NULL,
        MaterialLotId bigint NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        InternalLotNo nvarchar(120) NOT NULL,
        ProductionLotCode nvarchar(120) NULL,
        PackedQty decimal(19,6) NOT NULL,
        AddedBy nvarchar(128) NOT NULL,
        AddedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HandlingUnitContent_AddedAt DEFAULT SYSUTCDATETIME(),
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_HandlingUnitContent PRIMARY KEY(HandlingUnitContentId),
        CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot UNIQUE(HandlingUnitId),
        CONSTRAINT FK_FVN_HandlingUnitContent_HandlingUnit FOREIGN KEY(HandlingUnitId)
            REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HandlingUnitContent_MaterialLot FOREIGN KEY(MaterialLotId)
            REFERENCES MES.FVN_MaterialLot(MaterialLotId),
        CONSTRAINT CK_FVN_HandlingUnitContent_Qty CHECK(PackedQty>0)
    );
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitLabel',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_HandlingUnitLabel;
GO
CREATE VIEW MES.vw_FVN_HandlingUnitLabel
AS
SELECT h.HandlingUnitId,h.HandlingUnitUid,h.SiteCode,h.ContainerCode,h.QrPayload,
       h.HandlingUnitType,h.HandlingUnitStatus,
       c.PartNo,c.InternalLotNo,c.ProductionLotCode,c.PackedQty,
       ml.LotType,ml.LotStatus,h.CreatedAtUtc,h.SealedAtUtc
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Create;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Create
    @SiteCode nvarchar(30),@HandlingUnitType varchar(16)='BOX',@CreatedBy nvarchar(128),
    @HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(120) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CreatedBy=NULLIF(LTRIM(RTRIM(@CreatedBy)),N'');
    SET @HandlingUnitType=UPPER(LTRIM(RTRIM(ISNULL(@HandlingUnitType,'BOX'))));
    IF @SiteCode=N'' OR @CreatedBy IS NULL OR @HandlingUnitType NOT IN('BOX','PALLET','RETURNABLE')
        THROW 55553,N'Site, user or container type is invalid.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 55554,N'Site is inactive.',1;
    DECLARE @Uid uniqueidentifier=NEWID(),@Code nvarchar(80);
    SET @Code=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N'');
    SET @QrPayload=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);
    INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,CreatedBy)
    VALUES(@Uid,@SiteCode,@Code,@QrPayload,@HandlingUnitType,@CreatedBy);
    SET @HandlingUnitId=SCOPE_IDENTITY();
    SELECT @HandlingUnitId HandlingUnitId,@Code ContainerCode,@QrPayload QrPayload,'OPEN' HandlingUnitStatus;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AddLot',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_AddLot;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_AddLot
    @HandlingUnitId bigint,@MaterialLotId bigint,@PackedQty decimal(19,6),@Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
    IF @HandlingUnitId IS NULL OR @MaterialLotId IS NULL OR @PackedQty IS NULL OR @PackedQty<=0 OR @Actor IS NULL
        THROW 55555,N'HandlingUnit, MaterialLot, positive quantity and user are required.',1;
    BEGIN TRAN;
    DECLARE @Site nvarchar(30),@Status varchar(16),@Part nvarchar(100),@Lot nvarchar(120),
            @Type varchar(12),@BusinessCode nvarchar(120),@ExistingPart nvarchar(100),@ExistingLot bigint;
    SELECT @Site=SiteCode,@Status=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HandlingUnitId;
    IF @Site IS NULL OR @Status<>'OPEN'
        THROW 55556,N'Container not found or no longer OPEN.',1;
    SELECT @Part=PartNo,@Lot=LotNo,@Type=LotType
    FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK)
    WHERE MaterialLotId=@MaterialLotId AND SiteCode=@Site;
    IF @Part IS NULL THROW 55557,N'MaterialLot does not belong to this Site.',1;
    IF @Type='FG'
    BEGIN
        SELECT @BusinessCode=ProductionLotCode
        FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
        IF @BusinessCode IS NULL
            THROW 55558,N'FG LOT has no ProductionLotCode. Publish a LOT rule/register the LOT before packing.',1;
    END;
    SELECT @ExistingPart=PartNo,@ExistingLot=MaterialLotId
    FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK)
    WHERE HandlingUnitId=@HandlingUnitId;
    IF @ExistingLot IS NOT NULL AND (@ExistingLot<>@MaterialLotId OR @ExistingPart<>@Part)
        THROW 55559,N'Each container must contain one PartNo and one MaterialLot only. Create another container for another LOT.',1;
    IF @ExistingLot IS NULL
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HandlingUnitId,@MaterialLotId,@Part,@Lot,@BusinessCode,@PackedQty,@Actor);
    ELSE
        UPDATE MES.FVN_HandlingUnitContent SET PackedQty=PackedQty+@PackedQty,AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId;
    COMMIT;
    SELECT HandlingUnitId,ContainerCode,QrPayload,PartNo,InternalLotNo,ProductionLotCode,PackedQty,HandlingUnitStatus
    FROM MES.vw_FVN_HandlingUnitLabel WHERE HandlingUnitId=@HandlingUnitId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Seal',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Seal;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Seal
    @HandlingUnitId bigint,@Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
    IF @Actor IS NULL THROW 55560,N'Actor is required.',1;
    BEGIN TRAN;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HandlingUnitId AND HandlingUnitStatus='OPEN')
        THROW 55561,N'Container not found or not OPEN.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId AND PackedQty>0)
        THROW 55562,N'Cannot seal an empty container.',1;
    UPDATE MES.FVN_HandlingUnit SET HandlingUnitStatus='SEALED',SealedBy=@Actor,SealedAtUtc=SYSUTCDATETIME()
    WHERE HandlingUnitId=@HandlingUnitId;
    COMMIT;
    SELECT HandlingUnitId,ContainerCode,QrPayload,HandlingUnitStatus,SealedAtUtc
    FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HandlingUnitId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr
    @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @SiteCode=N'' OR @QrPayload IS NULL THROW 55563,N'Site and container QR are required.',1;
    SELECT HandlingUnitId,HandlingUnitUid,SiteCode,ContainerCode,QrPayload,
           HandlingUnitType,HandlingUnitStatus,PartNo,InternalLotNo,ProductionLotCode,
           PackedQty,LotType,LotStatus,CreatedAtUtc,SealedAtUtc
    FROM MES.vw_FVN_HandlingUnitLabel
    WHERE SiteCode=@SiteCode AND QrPayload=@QrPayload;
    IF @@ROWCOUNT=0 THROW 55564,N'Container QR was not found in this Site.',1;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MarkShipped',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_MarkShipped;
GO
CREATE PROCEDURE MES.usp_FVN_HandlingUnit_MarkShipped
    @HandlingUnitId bigint,@Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'');
    IF @Actor IS NULL THROW 55565,N'Actor is required.',1;
    UPDATE MES.FVN_HandlingUnit
       SET HandlingUnitStatus='SHIPPED',ShippedAtUtc=SYSUTCDATETIME()
    WHERE HandlingUnitId=@HandlingUnitId AND HandlingUnitStatus='SEALED';
    IF @@ROWCOUNT<>1 THROW 55566,N'Only a SEALED container can be marked SHIPPED.',1;
    SELECT HandlingUnitId,ContainerCode,QrPayload,HandlingUnitStatus,ShippedAtUtc
    FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HandlingUnitId;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='155')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('155',N'Handling unit container QR and packed LOT traceability');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='155';
GO
