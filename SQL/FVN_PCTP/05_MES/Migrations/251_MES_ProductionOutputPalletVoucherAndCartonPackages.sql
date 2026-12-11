/*
 Migration 251: pallet voucher and carton HU package generation for each output distribution line.
 Reuses MES.FVN_HandlingUnit_Create / AddLot / Seal from migration 155.
 No inventory posting occurs here. These are package identities and print snapshots only.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER. Rollback: Rollback/251_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58300,N'Migration 251 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='250')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='155')
    THROW 58301,N'Cần chạy migration 250 và 155 trước migration 251.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AddLot',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Seal',N'P') IS NULL
    THROW 58302,N'Thiếu nền Handling Unit migration 155.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputPalletVoucher
        (
            VoucherId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_OutputPalletVoucher PRIMARY KEY,
            DistributionLineId bigint NOT NULL,
            VoucherNo nvarchar(100) NOT NULL,
            QrPayload nvarchar(120) NOT NULL,
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            CustomerNo nvarchar(30) NULL,
            CatalogNo nvarchar(100) NULL,
            CustomerPartNo nvarchar(100) NULL,
            DestinationSlotId int NOT NULL,
            PlannedQty decimal(19,6) NOT NULL,
            QtyPerCarton int NOT NULL,
            QtyPerPallet int NOT NULL,
            IdempotencyKey nvarchar(180) NOT NULL,
            PackageStatus varchar(20) NOT NULL CONSTRAINT DF_FVN_OutputPalletVoucher_Status DEFAULT('READY_TO_PRINT'),
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputPalletVoucher_Created DEFAULT SYSUTCDATETIME(),
            CreatedBy nvarchar(100) NOT NULL,
            CONSTRAINT UQ_FVN_OutputPalletVoucher_Line UNIQUE(DistributionLineId),
            CONSTRAINT UQ_FVN_OutputPalletVoucher_No UNIQUE(VoucherNo),
            CONSTRAINT UQ_FVN_OutputPalletVoucher_Qr UNIQUE(QrPayload),
            CONSTRAINT UQ_FVN_OutputPalletVoucher_Idempotency UNIQUE(IdempotencyKey),
            CONSTRAINT FK_FVN_OutputPalletVoucher_Line FOREIGN KEY(DistributionLineId)
                REFERENCES MES.FVN_ProductionOutputDistributionLine(DistributionLineId),
            CONSTRAINT CK_FVN_OutputPalletVoucher_Qty CHECK(PlannedQty>0 AND QtyPerCarton>0 AND QtyPerPallet>0),
            CONSTRAINT CK_FVN_OutputPalletVoucher_Status CHECK(PackageStatus IN('READY_TO_PRINT','PRINTED','CANCELLED'))
        );
    END;

    IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'IdempotencyKey') IS NULL
        ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD IdempotencyKey nvarchar(180) NULL;

    UPDATE MES.FVN_ProductionOutputPalletVoucher
       SET IdempotencyKey=N'LEGACY-VOUCHER-'+CONVERT(nvarchar(30),VoucherId)
     WHERE IdempotencyKey IS NULL;
    IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher')
              AND name=N'IdempotencyKey' AND is_nullable=1)
        ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ALTER COLUMN IdempotencyKey nvarchar(180) NOT NULL;
    IF NOT EXISTS(SELECT 1 FROM sys.key_constraints
                  WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher')
                    AND name=N'UQ_FVN_OutputPalletVoucher_Idempotency')
        ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD CONSTRAINT UQ_FVN_OutputPalletVoucher_Idempotency UNIQUE(IdempotencyKey);

    IF OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputPallet
        (
            PalletId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_OutputPallet PRIMARY KEY,
            VoucherId bigint NOT NULL,
            PalletNo int NOT NULL,
            QrPayload nvarchar(120) NOT NULL,
            PlannedQty decimal(19,6) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputPallet_Created DEFAULT SYSUTCDATETIME(),
            CONSTRAINT FK_FVN_OutputPallet_Voucher FOREIGN KEY(VoucherId)
                REFERENCES MES.FVN_ProductionOutputPalletVoucher(VoucherId),
            CONSTRAINT UQ_FVN_OutputPallet_No UNIQUE(VoucherId,PalletNo),
            CONSTRAINT UQ_FVN_OutputPallet_Qr UNIQUE(QrPayload),
            CONSTRAINT CK_FVN_OutputPallet_Qty CHECK(PalletNo>0 AND PlannedQty>0)
        );
    END;

    IF OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputCarton
        (
            CartonId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_OutputCarton PRIMARY KEY,
            PalletId bigint NOT NULL,
            HandlingUnitId bigint NOT NULL,
            CartonNo int NOT NULL,
            PlannedQty decimal(19,6) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputCarton_Created DEFAULT SYSUTCDATETIME(),
            CONSTRAINT FK_FVN_OutputCarton_Pallet FOREIGN KEY(PalletId)
                REFERENCES MES.FVN_ProductionOutputPallet(PalletId),
            CONSTRAINT FK_FVN_OutputCarton_HU FOREIGN KEY(HandlingUnitId)
                REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
            CONSTRAINT UQ_FVN_OutputCarton_HU UNIQUE(HandlingUnitId),
            CONSTRAINT UQ_FVN_OutputCarton_No UNIQUE(PalletId,CartonNo),
            CONSTRAINT CK_FVN_OutputCarton_Qty CHECK(CartonNo>0 AND PlannedQty>0)
        );
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild
    @DistributionLineId bigint,
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @DistributionLineId<=0 OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 58303,N'DistributionLineId, ActorCode và IdempotencyKey là bắt buộc.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @DistributionId bigint,@Site nvarchar(30),@Part nvarchar(100),@MaterialLotId bigint,
                @LotNo nvarchar(120),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100),
                @CustomerPartNo nvarchar(100),@DestinationSlotId int,@Qty decimal(19,6),
                @QtyPerCarton int,@QtyPerPallet int,@ExistingVoucherId bigint,
                @VoucherId bigint,@VoucherNo nvarchar(100),@VoucherQr nvarchar(120),@ExistingKey nvarchar(180),
                @PalletCount int,@PalletNo int,@PalletId bigint,@PalletQty decimal(19,6),
                @PalletRemaining decimal(19,6),@TotalRemaining decimal(19,6),
                @CartonQty decimal(19,6),@CartonNo int,@HuId bigint,@HuQr nvarchar(120),
                @CartonNoOverall int,@PackageQty decimal(19,6);

        SELECT @ExistingVoucherId=VoucherId,@ExistingKey=IdempotencyKey
        FROM MES.FVN_ProductionOutputPalletVoucher WITH(UPDLOCK,HOLDLOCK)
        WHERE DistributionLineId=@DistributionLineId;
        IF @ExistingVoucherId IS NOT NULL
        BEGIN
            IF @ExistingKey<>@IdempotencyKey
                THROW 58310,N'Dòng phân chia đã tạo package bằng idempotency key khác.',1;
            SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherId=@ExistingVoucherId
                ORDER BY PalletNo,CartonNo;
            COMMIT TRANSACTION;
            RETURN;
        END;

        SELECT @DistributionId=d.DistributionId,@Site=d.SiteCode,@Part=d.PartNo,
               @MaterialLotId=d.MaterialLotId,@LotNo=ml.LotNo,
               @CustomerNo=l.CustomerNo,@CatalogNo=l.CatalogNo,@CustomerPartNo=l.CustomerPartNo,
               @DestinationSlotId=l.DestinationSlotId,@Qty=l.Qty,
               @QtyPerCarton=l.QtyPerCarton,@QtyPerPallet=l.QtyPerPallet
        FROM MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
          ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
        WHERE l.DistributionLineId=@DistributionLineId;

        IF @DistributionId IS NULL
            THROW 58304,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
        IF @Qty<=0 OR @QtyPerCarton<=0 OR @QtyPerPallet<=0 OR @LotNo IS NULL
            THROW 58305,N'Số lượng, pack spec hoặc MaterialLot chưa hợp lệ.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine
                  WHERE DistributionLineId=@DistributionLineId AND ReceivedQty>0)
            THROW 58306,N'Không thể tạo lại package sau khi đã có nhận kho.',1;

        SET @VoucherNo=N'FG-'+@Site+N'-'+CONVERT(nvarchar(30),@DistributionId)+N'-'+CONVERT(nvarchar(12),@DistributionLineId);
        SET @VoucherQr=N'FVN-PALLET:'+CONVERT(nvarchar(36),NEWID());
        INSERT MES.FVN_ProductionOutputPalletVoucher
            (DistributionLineId,VoucherNo,QrPayload,SiteCode,PartNo,MaterialLotId,CustomerNo,
             CatalogNo,CustomerPartNo,DestinationSlotId,PlannedQty,QtyPerCarton,QtyPerPallet,IdempotencyKey,CreatedBy)
        VALUES
            (@DistributionLineId,@VoucherNo,@VoucherQr,@Site,@Part,@MaterialLotId,@CustomerNo,
             @CatalogNo,@CustomerPartNo,@DestinationSlotId,@Qty,@QtyPerCarton,@QtyPerPallet,@IdempotencyKey,@ActorCode);
        SET @VoucherId=SCOPE_IDENTITY();

        SET @PalletCount=CONVERT(int,CEILING(@Qty/CONVERT(decimal(19,6),@QtyPerPallet)));
        SET @PalletNo=1;
        SET @TotalRemaining=@Qty;
        SET @CartonNoOverall=0;

        WHILE @PalletNo<=@PalletCount AND @TotalRemaining>0
        BEGIN
            SET @PalletQty=CASE WHEN @TotalRemaining>@QtyPerPallet THEN @QtyPerPallet ELSE @TotalRemaining END;
            INSERT MES.FVN_ProductionOutputPallet(VoucherId,PalletNo,QrPayload,PlannedQty)
            VALUES(@VoucherId,@PalletNo,N'FVN-PALLET-UNIT:'+CONVERT(nvarchar(36),NEWID()),@PalletQty);
            SET @PalletId=SCOPE_IDENTITY();
            SET @PalletRemaining=@PalletQty;
            SET @CartonNo=1;

            WHILE @PalletRemaining>0
            BEGIN
                SET @CartonQty=CASE WHEN @PalletRemaining>@QtyPerCarton THEN @QtyPerCarton ELSE @PalletRemaining END;
                SET @HuId=NULL;
                SET @HuQr=NULL;
                EXEC MES.usp_FVN_HandlingUnit_Create
                    @SiteCode=@Site,@HandlingUnitType='BOX',@CreatedBy=@ActorCode,
                    @HandlingUnitId=@HuId OUTPUT,@QrPayload=@HuQr OUTPUT WITH RESULT SETS NONE;
                EXEC MES.usp_FVN_HandlingUnit_AddLot
                    @HandlingUnitId=@HuId,@MaterialLotId=@MaterialLotId,@PackedQty=@CartonQty,@Actor=@ActorCode WITH RESULT SETS NONE;
                EXEC MES.usp_FVN_HandlingUnit_Seal @HandlingUnitId=@HuId,@Actor=@ActorCode WITH RESULT SETS NONE;

                INSERT MES.FVN_ProductionOutputCarton(PalletId,HandlingUnitId,CartonNo,PlannedQty)
                VALUES(@PalletId,@HuId,@CartonNo,@CartonQty);
                SET @CartonNoOverall=@CartonNoOverall+1;
                SET @PalletRemaining=@PalletRemaining-@CartonQty;
                SET @TotalRemaining=@TotalRemaining-@CartonQty;
                SET @CartonNo=@CartonNo+1;
            END;
            SET @PalletNo=@PalletNo+1;
        END;

        IF @TotalRemaining<>0
            THROW 58307,N'Không phân bổ hết số lượng vào carton/pallet; transaction đã bị hủy.',1;

        SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherId=@VoucherId
            ORDER BY PalletNo,CartonNo;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputPackagePrint',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputPackagePrint;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputPackagePrint
AS
SELECT v.VoucherId,v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.PackageStatus,
       v.SiteCode,v.PartNo,v.MaterialLotId,v.CustomerNo,c.CustomerName,
       v.CatalogNo,v.CustomerPartNo,v.DestinationSlotId,sm.LocationNo AS DestinationLocation,
       v.PlannedQty AS VoucherQty,v.QtyPerCarton,v.QtyPerPallet,
       p.PalletId,p.PalletNo,p.QrPayload AS PalletQrPayload,p.PlannedQty AS PalletQty,
       ct.CartonId,ct.CartonNo,ct.PlannedQty AS CartonQty,
       h.HandlingUnitId,h.ContainerCode,h.QrPayload AS CartonQrPayload,
       hc.InternalLotNo,hc.ProductionLotCode
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
LEFT JOIN IFS.FVN_Customer c ON c.CustomerNo=v.CustomerNo
LEFT JOIN MES.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletVoucherResolve',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PalletVoucherResolve AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PalletVoucherResolve
    @SiteCode nvarchar(30),
    @QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @SiteCode=N'' OR @QrPayload IS NULL
        THROW 58308,N'SiteCode và Pallet QR là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher
                  WHERE SiteCode=@SiteCode AND QrPayload=@QrPayload AND PackageStatus<>'CANCELLED')
       AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet
                      WHERE QrPayload=@QrPayload AND VoucherId IN
                       (SELECT VoucherId FROM MES.FVN_ProductionOutputPalletVoucher
                        WHERE SiteCode=@SiteCode AND PackageStatus<>'CANCELLED'))
        THROW 58309,N'Pallet voucher QR không tồn tại trong Site.',1;
    SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint
    WHERE SiteCode=@SiteCode AND (VoucherQrPayload=@QrPayload OR PalletQrPayload=@QrPayload)
    ORDER BY PalletNo,CartonNo;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('251',N'Production output pallet vouchers and carton HU packages per distribution line');
GO
