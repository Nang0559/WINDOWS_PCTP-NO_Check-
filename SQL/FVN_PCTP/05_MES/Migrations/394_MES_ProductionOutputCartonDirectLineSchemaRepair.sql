/*
  Migration 394: forward repair for 393 carton direct-line schema and dependent modules.
  SQL Server 2016 / compatibility 130. Idempotent schema guards; no data rewrite.
  Run after 392. Can repair a partially applied 393 whether or not 393 reached its ledger insert.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67600,N'Migration 394 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 67601,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='392')
    THROW 67602,N'Migration 392 must be present before 394.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceivingSlots',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P') IS NULL
    THROW 67603,N'Production output base tables/procedures are missing.',1;
GO
/* Repair schema in its own batch before compiling any dependent module. */
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'PackageMode') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD PackageMode varchar(10) NOT NULL
      CONSTRAINT DF_FVN_OutputVoucher_PackageMode_394 DEFAULT('PALLET') WITH VALUES;
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputCarton ADD DistributionLineId bigint NULL;
/* Remove known legacy blockers before changing PalletId nullability. */
IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UQ_FVN_OutputCarton_No')
    ALTER TABLE MES.FVN_ProductionOutputCarton DROP CONSTRAINT UQ_FVN_OutputCarton_No;
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'CK_FVN_OutputCarton_Parent')
    ALTER TABLE MES.FVN_ProductionOutputCarton DROP CONSTRAINT CK_FVN_OutputCarton_Parent;
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NOT NULL
 AND EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'PalletId' AND is_nullable=0)
    ALTER TABLE MES.FVN_ProductionOutputCarton ALTER COLUMN PalletId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NULL
 OR COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'PackageMode') IS NULL
 OR COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NULL
    THROW 67604,N'Required CARTON schema repair did not complete; dependent modules were not compiled.',1;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'DistributionLineId') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'FK_FVN_OutputCarton_DistributionLine')
    ALTER TABLE MES.FVN_ProductionOutputCarton WITH CHECK ADD CONSTRAINT FK_FVN_OutputCarton_DistributionLine
      FOREIGN KEY(DistributionLineId) REFERENCES MES.FVN_ProductionOutputDistributionLine(DistributionLineId);
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'PackageMode') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'CK_FVN_OutputVoucher_PackageMode')
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher WITH CHECK ADD CONSTRAINT CK_FVN_OutputVoucher_PackageMode CHECK(PackageMode IN('PALLET','CARTON'));
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'CK_FVN_OutputCarton_Parent')
    ALTER TABLE MES.FVN_ProductionOutputCarton WITH CHECK ADD CONSTRAINT CK_FVN_OutputCarton_Parent
      CHECK((PalletId IS NOT NULL AND DistributionLineId IS NULL) OR (PalletId IS NULL AND DistributionLineId IS NOT NULL));
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'PalletId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'CartonNo') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UX_FVN_OutputCarton_PalletNo')
    CREATE UNIQUE INDEX UX_FVN_OutputCarton_PalletNo ON MES.FVN_ProductionOutputCarton(PalletId,CartonNo) WHERE PalletId IS NOT NULL;
IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NOT NULL
 AND COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'CartonNo') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UX_FVN_OutputCarton_LineNo')
    CREATE UNIQUE INDEX UX_FVN_OutputCarton_LineNo ON MES.FVN_ProductionOutputCarton(DistributionLineId,CartonNo) WHERE DistributionLineId IS NOT NULL;
GO
/* PackageBuild CARTON-only branch; PALLET mode delegates to the exact preserved 386 implementation. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild
    @DistributionLineId bigint,@ActorCode nvarchar(100),@IdempotencyKey nvarchar(180),
    @Labels MES.tt_FVN_LabelQr READONLY
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @DistributionLineId IS NULL OR @DistributionLineId<=0 OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 67514,N'DistributionLineId, ActorCode vÃ  IdempotencyKey lÃ  báº¯t buá»™c.',1;
    DECLARE @Mode varchar(10),@ExistingId bigint,@ExistingKey nvarchar(180),@Site nvarchar(30),@Part nvarchar(100),
            @MaterialLotId bigint,@LotNo nvarchar(120),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100),
            @CustomerPartNo nvarchar(100),@SlotId int,@Qty decimal(19,6),@PerCarton int,@Handed datetime2(3),
            @RunNo int,@Uom nvarchar(20),@LineReceived decimal(19,6),@Remaining decimal(19,6),
            @CartonQty decimal(19,6),@CartonNo int=1,@HuId bigint,@HuLabelId varchar(36),@HuQr nvarchar(850),
            @Key nvarchar(180),@Expected int=0,@Got int=(SELECT COUNT(*) FROM @Labels),@VoucherNo nvarchar(100);
    SELECT @ExistingId=v.VoucherId,@ExistingKey=v.IdempotencyKey,@Mode=l.LabelMode
    FROM MES.FVN_ProductionOutputPalletVoucher v WITH(UPDLOCK,HOLDLOCK)
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    WHERE v.DistributionLineId=@DistributionLineId;
    IF @ExistingId IS NOT NULL
    BEGIN
        IF @ExistingKey<>@IdempotencyKey THROW 67515,N'DÃ²ng phÃ¢n chia Ä‘Ã£ Ä‘Æ°á»£c Ä‘Ã³ng gÃ³i báº±ng idempotency key khÃ¡c.',1;
        SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherId=@ExistingId ORDER BY PalletNo,CartonNo;
        RETURN;
    END;
    SELECT @Mode=l.LabelMode,@Site=d.SiteCode,@Part=d.PartNo,@MaterialLotId=d.MaterialLotId,@LotNo=ml.LotNo,
           @CustomerNo=l.CustomerNo,@CatalogNo=l.CatalogNo,@CustomerPartNo=l.CustomerPartNo,
           @SlotId=l.DestinationSlotId,@Qty=l.Qty,@PerCarton=l.QtyPerCarton,@LineReceived=l.ReceivedQty,
           @Handed=d.HandedOverAtUtc,@RunNo=ISNULL(s.RunNo,1),
           @Uom=LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20)
    FROM MES.FVN_ProductionOutputDistributionLine l
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
    LEFT JOIN MES.FVN_ProductionOutputSupplement s ON s.SupplementId=d.SupplementId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo
    WHERE l.DistributionLineId=@DistributionLineId;
    IF @Mode IS NULL THROW 67516,N'DÃ²ng phÃ¢n chia khÃ´ng tá»“n táº¡i hoáº·c Ä‘Ã£ há»§y.',1;
    IF @Mode<>'CARTON'
    BEGIN
        EXEC MES.usp_FVN_ProductionOutput_PackageBuild_PalletLegacy393
             @DistributionLineId=@DistributionLineId,@ActorCode=@ActorCode,@IdempotencyKey=@IdempotencyKey,@Labels=@Labels;
        RETURN;
    END;
    IF @Handed IS NULL OR @Qty<=0 OR @PerCarton IS NULL OR @PerCarton<=0 OR @LotNo IS NULL
        THROW 67517,N'ChÆ°a bÃ n giao hoáº·c thiáº¿u quy cÃ¡ch carton/LOT; khÃ´ng thá»ƒ táº¡o HU.',1;
    IF @LineReceived>0 THROW 67518,N'KhÃ´ng thá»ƒ dá»±ng láº¡i package sau khi Ä‘Ã£ nháº­n má»™t pháº§n.',1;
    IF CEILING(@Qty/CONVERT(decimal(19,6),@PerCarton))<>@Got
        THROW 67519,N'Sá»‘ QR thÃ¹ng khÃ´ng khá»›p sá»‘ lÆ°á»£ng theo quy cÃ¡ch; láº¥y láº¡i PackagePlan.',1;
    IF EXISTS(SELECT LabelId FROM @Labels GROUP BY LabelId HAVING COUNT(*)>1)
        THROW 67521,N'LabelId thÃ¹ng bá»‹ láº·p trong batch.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        SET @VoucherNo=N'FG-CARTON-'+@Site+N'-'+CONVERT(nvarchar(30),@DistributionLineId);
        INSERT MES.FVN_ProductionOutputPalletVoucher
            (DistributionLineId,VoucherNo,QrPayload,LabelId,SiteCode,PartNo,MaterialLotId,CustomerNo,CatalogNo,
             CustomerPartNo,DestinationSlotId,PlannedQty,QtyPerCarton,QtyPerPallet,PackageMode,IdempotencyKey,
             PackageStatus,CreatedBy,RunNo,HandedOverAtUtc,HandedOverBy)
        SELECT @DistributionLineId,@VoucherNo,NULL,NULL,@Site,@Part,@MaterialLotId,@CustomerNo,@CatalogNo,
               @CustomerPartNo,@SlotId,@Qty,@PerCarton,NULL,'CARTON',@IdempotencyKey,'READY_TO_PRINT',@ActorCode,
               @RunNo,d.HandedOverAtUtc,d.HandedOverBy
        FROM MES.FVN_ProductionOutputDistributionLine l JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
        WHERE l.DistributionLineId=@DistributionLineId;
        SET @Remaining=@Qty;
        WHILE @Remaining>0
        BEGIN
            SET @CartonQty=CASE WHEN @Remaining>@PerCarton THEN @PerCarton ELSE @Remaining END;
            SET @Key=N'OUTPKG-CARTON:'+CONVERT(nvarchar(20),@DistributionLineId)+N':C'+CONVERT(nvarchar(10),@CartonNo);
            SELECT @HuLabelId=LabelId FROM MES.FVN_LabelIdentity
            WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory='FG' AND LabelType='CARTON';
            SELECT @HuQr=QrPayload FROM @Labels WHERE LabelId=@HuLabelId;
            IF @HuLabelId IS NULL OR @HuQr IS NULL OR MES.ufn_FVN_QrV3SingleLotMatches(@HuQr,@HuLabelId,'FG','CARTON',@Site,@Part,@LotNo,@CartonQty,@Uom)=0
                THROW 67522,N'Thiáº¿u QR carton FVN v3 hoáº·c QR khÃ´ng khá»›p LabelId/LOT/Qty.',1;
            SET @Expected+=1; SET @HuId=NULL;
            EXEC MES.usp_FVN_HandlingUnit_Create @SiteCode=@Site,@HandlingUnitType='BOX',@CreatedBy=@ActorCode,
                 @LabelId=@HuLabelId,@QrPayload=@HuQr,@HandlingUnitId=@HuId OUTPUT;
            EXEC MES.usp_FVN_HandlingUnit_AddLot @HandlingUnitId=@HuId,@MaterialLotId=@MaterialLotId,
                 @PackedQty=@CartonQty,@Actor=@ActorCode;
            EXEC MES.usp_FVN_HandlingUnit_Seal @HandlingUnitId=@HuId,@Actor=@ActorCode;
            INSERT MES.FVN_ProductionOutputCarton(PalletId,DistributionLineId,HandlingUnitId,CartonNo,PlannedQty)
                VALUES(NULL,@DistributionLineId,@HuId,@CartonNo,@CartonQty);
            SET @Remaining-=@CartonQty; SET @CartonNo+=1;
        END;
        IF @Expected<>@Got THROW 67523,N'Sá»‘ QR gá»­i lÃªn khÃ´ng Ä‘Ãºng sá»‘ carton trong káº¿ hoáº¡ch.',1;
        SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherNo=@VoucherNo ORDER BY CartonNo;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputPackagePrint',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionOutputPackagePrint;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputPackagePrint
AS
SELECT v.VoucherId,v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.PackageStatus,
       v.SiteCode,v.PartNo,v.MaterialLotId,v.CustomerNo,cust.CustomerName,
       v.CatalogNo,v.CustomerPartNo,v.DestinationSlotId,sm.LocationNo AS DestinationLocation,
       v.PlannedQty AS VoucherQty,v.QtyPerCarton,v.QtyPerPallet,dl.LabelMode AS PackageMode,
       p.PalletId,p.PalletNo,p.QrPayload AS PalletQrPayload,p.PlannedQty AS PalletQty,
       ct.CartonId,ct.CartonNo,ct.PlannedQty AS CartonQty,
       h.HandlingUnitId,h.ContainerCode,h.QrPayload AS CartonQrPayload,
       hc.InternalLotNo,hc.ProductionLotCode,o.ProductionDate,o.ShiftCode,ip.Description AS PartDescription
FROM MES.FVN_ProductionOutputPalletVoucher v
LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct
  ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=dl.DistributionId
JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=d.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId
OUTER APPLY (SELECT TOP (1) x.Description FROM IFS.FVN_InventoryPart x
             WHERE x.SiteCode=v.SiteCode AND x.PartNo=v.PartNo) ip
LEFT JOIN IFS.FVN_Customer cust ON cust.CustomerNo=v.CustomerNo
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt
    @SiteCode nvarchar(30),@PalletQr nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'');
    IF @SiteCode=N'' OR @PalletQr IS NULL THROW 67530,N'SiteCode vÃ  QR Pallet/carton lÃ  báº¯t buá»™c.',1;
    IF NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher v
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
        WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED') AND v.HandedOverAtUtc IS NOT NULL
          AND (p.QrPayload=@PalletQr OR (l.LabelMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr))
    ) THROW 67531,N'QR khÃ´ng thuá»™c pallet/carton Ä‘Ã£ bÃ n giao há»£p lá»‡ trong Site nÃ y.',1;

    SELECT v.VoucherNo AS [Phiáº¿u],p.PalletNo AS [Pallet],p.QrPayload AS PalletQrPayload,
           sm.LocationNo AS [Kho nháº­n],wh.Name AS WarehouseName,v.PartNo AS [MÃ£ SP],ml.LotNo AS [LOT],
           ct.CartonId,ct.CartonNo AS [ThÃ¹ng],h.ContainerCode AS [MÃ£ HU],h.QrPayload AS CartonQrPayload,
           h.HandlingUnitStatus AS [Tráº¡ng thÃ¡i HU],lc.LifecycleState AS [VÃ²ng Ä‘á»i HU],
           ct.PlannedQty AS [SL tem HU],ct.ReceivedQty AS [SL Ä‘Ã£ nháº­p],
           CONVERT(decimal(19,6),ct.PlannedQty-ct.ReceivedQty) AS RemainingQty,
           CONVERT(bit,CASE WHEN ct.ReceivedQty>=ct.PlannedQty THEN 1 ELSE 0 END) AS IsReceived,
            l.LabelMode AS PackageMode
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=v.SiteCode AND ml.PartNo=v.PartNo AND ml.MaterialLotId=v.MaterialLotId
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_Slot ds ON ds.SiteCode=v.SiteCode AND ds.SlotId=v.DestinationSlotId AND ds.IsActive=1
    JOIN dbo.FVN_Rack dr ON dr.SiteCode=ds.SiteCode AND dr.RackId=ds.RackId AND dr.IsActive=1
    JOIN dbo.FVN_Warehouse wh ON wh.SiteCode=dr.SiteCode AND wh.WarehouseId=dr.WarehouseId AND wh.IsActive=1 AND wh.AreaCode='FG'
        AND wh.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
    LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED') AND v.HandedOverAtUtc IS NOT NULL
      AND (p.QrPayload=@PalletQr OR (l.LabelMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr))
    ORDER BY p.PalletNo,ct.CartonNo;
END;
GO

/* Resolve the same FG warehouse for either a pallet QR or a standalone Carton QR. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceivingSlots
 @SiteCode nvarchar(30),@PalletQr nvarchar(850)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'');
 IF @SiteCode=N'' OR @PalletQr IS NULL THROW 67532,N'SiteCode vÃ  QR pallet/carton lÃ  báº¯t buá»™c.',1;
 DECLARE @WarehouseId int,@WarehouseCount int;
 SELECT @WarehouseId=MIN(dw.WarehouseId),@WarehouseCount=COUNT(DISTINCT dw.WarehouseId)
 FROM MES.FVN_ProductionOutputPalletVoucher v
 JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
 JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
 LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
 JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
 JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
 JOIN dbo.FVN_Slot ds ON ds.SiteCode=v.SiteCode AND ds.SlotId=v.DestinationSlotId AND ds.IsActive=1
 JOIN dbo.FVN_Rack dr ON dr.SiteCode=ds.SiteCode AND dr.RackId=ds.RackId AND dr.IsActive=1
 JOIN dbo.FVN_Warehouse dw ON dw.SiteCode=dr.SiteCode AND dw.WarehouseId=dr.WarehouseId AND dw.IsActive=1
       AND dw.AreaCode='FG' AND dw.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
 WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED') AND v.HandedOverAtUtc IS NOT NULL
   AND (p.QrPayload=@PalletQr OR (l.LabelMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr));
 IF ISNULL(@WarehouseCount,0)<>1 OR @WarehouseId IS NULL THROW 67533,N'QR pháº£i Ä‘Æ°á»£c bÃ n giao duy nháº¥t tá»›i má»™t kho FG há»£p lá»‡.',1;
 IF NOT EXISTS
 (
   SELECT 1 FROM dbo.FVN_Slot a0 JOIN dbo.FVN_Rack ar ON ar.SiteCode=a0.SiteCode AND ar.RackId=a0.RackId
   JOIN dbo.FVN_SlotMesLocation am ON am.SiteCode=a0.SiteCode AND am.SlotId=a0.SlotId AND am.IsPrimary=1 AND am.IsActive=1
   JOIN dbo.FVN_InventoryAreaSlot aa ON aa.SiteCode=a0.SiteCode AND aa.SlotId=a0.SlotId AND aa.IsActive=1 AND aa.AreaCode='FG'
   JOIN MES.FVN_IfsInventoryLocation al ON al.SiteCode=am.SiteCode AND al.LocationNo=am.LocationNo AND al.IsActive=1
   WHERE a0.SiteCode=@SiteCode AND a0.IsActive=1 AND a0.SlotNumber=1 AND ar.IsActive=1 AND ar.RackName=N'A0' AND ar.WarehouseId=@WarehouseId
 ) THROW 67534,N'Kho FG Ä‘Ã­ch chÆ°a cÃ³ A0 riÃªng Ä‘ang hoáº¡t Ä‘á»™ng vÃ  Ä‘Æ°á»£c map Location.',1;
 SELECT s.SlotId,r.RackName+N' / Slot '+CONVERT(nvarchar(12),s.SlotNumber) AS SlotDisplay,
        CONVERT(bit,CASE WHEN r.RackName=N'A0' AND s.SlotNumber=1 THEN 1 ELSE 0 END) AS IsA0,
        sm.LocationNo AS [Kho nháº­n],w.Name AS WarehouseName
 FROM dbo.FVN_Slot s JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1 AND w.AreaCode='FG'
       AND w.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
 JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
 JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
 JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
 WHERE s.SiteCode=@SiteCode AND s.IsActive=1 AND w.WarehouseId=@WarehouseId
 ORDER BY CASE WHEN r.RackName=N'A0' AND s.SlotNumber=1 THEN 0 ELSE 1 END,r.RackName,s.SlotNumber;
END;
GO
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly
 @SiteCode nvarchar(30),@CartonQr nvarchar(850),@ReceiveQty decimal(19,6),@ActorCode nvarchar(100),
 @IdempotencyKey nvarchar(180),@TargetSlotId int
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @CartonQr=NULLIF(LTRIM(RTRIM(@CartonQr)),N'');
 SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N''); SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
 IF @@TRANCOUNT=0 THROW 67540,N'ReceiptClaimCartonOnly pháº£i cháº¡y trong UnitOfWork transaction cÃ¹ng MOVE vÃ  ReceiptComplete.',1;
 IF @SiteCode=N'' OR @CartonQr IS NULL OR @ReceiveQty IS NULL OR @ReceiveQty<=0 OR @ReceiveQty<>ROUND(@ReceiveQty,0)
   OR @ActorCode IS NULL OR @IdempotencyKey IS NULL OR @TargetSlotId IS NULL OR @TargetSlotId<=0
   THROW 67541,N'Site, QR thÃ¹ng, Qty, Actor, idempotency vÃ  Slot nháº­n lÃ  báº¯t buá»™c.',1;
 DECLARE @ReceiptId bigint;
 SELECT @ReceiptId=ReceiptId FROM MES.FVN_ProductionOutputReceipt WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey;
 IF @ReceiptId IS NOT NULL
 BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt r
       JOIN MES.FVN_ProductionOutputCarton c ON c.CartonId=r.CartonId AND c.PalletId IS NULL
       JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=c.DistributionLineId
       JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId AND l.LabelMode='CARTON'
       JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
       WHERE r.ReceiptId=@ReceiptId AND r.Qty=@ReceiveQty AND h.QrPayload=@CartonQr AND v.SiteCode=@SiteCode
         AND COALESCE(r.DestinationSlotId,v.DestinationSlotId)=@TargetSlotId AND r.ReceiptStatus='POSTED')
       THROW 67542,N'IdempotencyKey Ä‘Ã£ dÃ¹ng cho QR/Qty/Slot khÃ¡c hoáº·c receipt chÆ°a POSTED.',1;
   SELECT r.ReceiptId,r.ReceiptStatus,r.Qty,r.InventoryTransactionId,
          CONVERT(bit,CASE WHEN r.ReceiptStatus='POSTED' THEN 1 ELSE 0 END) AS AlreadyPosted,
          v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,@TargetSlotId AS TargetSlotId,
          c.PlannedQty-c.ReceivedQty AS CartonRemainingQty,l.Qty-l.ReceivedQty AS LineRemainingQty
   FROM MES.FVN_ProductionOutputReceipt r JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=r.DistributionLineId
   JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=r.DistributionLineId
   JOIN MES.FVN_ProductionOutputCarton c ON c.CartonId=r.CartonId WHERE r.ReceiptId=@ReceiptId;
   RETURN;
 END;
 DECLARE @LineId bigint,@CartonId bigint,@Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@LotId bigint,
         @SourceSlotId int,@AssignedSlotId int,@LineQty decimal(19,6),@LineReceived decimal(19,6),
         @CartonQty decimal(19,6),@CartonReceived decimal(19,6),@HuStatus varchar(16);
 SELECT @LineId=l.DistributionLineId,@CartonId=c.CartonId,@Site=v.SiteCode,@Part=v.PartNo,@LotNo=ml.LotNo,
        @LotId=v.MaterialLotId,@SourceSlotId=d.SourceSlotId,@AssignedSlotId=v.DestinationSlotId,
        @LineQty=l.Qty,@LineReceived=l.ReceivedQty,@CartonQty=c.PlannedQty,@CartonReceived=c.ReceivedQty,
        @HuStatus=h.HandlingUnitStatus
 FROM MES.FVN_ProductionOutputPalletVoucher v WITH(UPDLOCK,HOLDLOCK)
 JOIN MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK) ON l.DistributionLineId=v.DistributionLineId AND l.LabelMode='CARTON'
 JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK) ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
 JOIN MES.FVN_ProductionOutputCarton c WITH(UPDLOCK,HOLDLOCK) ON c.DistributionLineId=l.DistributionLineId AND c.PalletId IS NULL
 JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
 JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=v.MaterialLotId
 WHERE v.SiteCode=@SiteCode AND l.LabelMode='CARTON' AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
   AND v.HandedOverAtUtc IS NOT NULL AND h.QrPayload=@CartonQr;
 IF @LineId IS NULL OR @HuStatus<>'SEALED' THROW 67543,N'KhÃ´ng tÃ¬m tháº¥y carton-only HU Ä‘Ã£ bÃ n giao/SEALED trong Site.',1;
 IF @ReceiveQty>@CartonQty-@CartonReceived OR @ReceiveQty>@LineQty-@LineReceived
   THROW 67544,N'Sá»‘ lÆ°á»£ng nháº­n vÆ°á»£t sá»‘ lÆ°á»£ng cÃ²n láº¡i cá»§a thÃ¹ng hoáº·c dÃ²ng phÃ¢n chia.',1;
 IF @SourceSlotId IS NULL OR @AssignedSlotId IS NULL OR @LotNo IS NULL
   THROW 67545,N'Thiáº¿u LOT hoáº·c Slot bÃ n giao Ä‘á»ƒ nháº­n carton.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation sm JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
   WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@SourceSlotId AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='WIP')
   THROW 67546,N'Slot nguá»“n khÃ´ng cÃ²n lÃ  Slot WIP há»£p lá»‡.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot chosen JOIN dbo.FVN_Rack cr ON cr.SiteCode=chosen.SiteCode AND cr.RackId=chosen.RackId
   JOIN dbo.FVN_Warehouse cw ON cw.SiteCode=cr.SiteCode AND cw.WarehouseId=cr.WarehouseId
   JOIN dbo.FVN_Slot assigned ON assigned.SiteCode=@SiteCode AND assigned.SlotId=@AssignedSlotId
   JOIN dbo.FVN_Rack ar ON ar.SiteCode=assigned.SiteCode AND ar.RackId=assigned.RackId
   JOIN dbo.FVN_Warehouse aw ON aw.SiteCode=ar.SiteCode AND aw.WarehouseId=ar.WarehouseId
   JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=chosen.SiteCode AND sm.SlotId=chosen.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
   JOIN dbo.FVN_InventoryAreaSlot area ON area.SiteCode=chosen.SiteCode AND area.SlotId=chosen.SlotId AND area.IsActive=1 AND area.AreaCode='FG'
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE chosen.SiteCode=@SiteCode AND chosen.SlotId=@TargetSlotId AND chosen.IsActive=1 AND cr.IsActive=1 AND ar.IsActive=1
     AND cw.IsActive=1 AND aw.IsActive=1 AND cw.AreaCode='FG' AND aw.AreaCode='FG'
     AND cw.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
     AND aw.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP') AND cw.WarehouseId=aw.WarehouseId)
   THROW 67547,N'Slot nháº­n pháº£i thuá»™c Ä‘Ãºng kho FG Ä‘Ã£ bÃ n giao vÃ  cÃ³ Location IFS hoáº¡t Ä‘á»™ng.',1;
 INSERT MES.FVN_ProductionOutputReceipt(DistributionLineId,CartonId,DestinationSlotId,Qty,IdempotencyKey,ReceiptStatus,CreatedBy)
 VALUES(@LineId,@CartonId,@TargetSlotId,@ReceiveQty,@IdempotencyKey,'PENDING',@ActorCode);
 SET @ReceiptId=SCOPE_IDENTITY();
 SELECT @ReceiptId AS ReceiptId,'PENDING' AS ReceiptStatus,@ReceiveQty AS Qty,CAST(NULL AS bigint) AS InventoryTransactionId,
        CAST(0 AS bit) AS AlreadyPosted,v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,@TargetSlotId AS TargetSlotId,
        @CartonQty-@CartonReceived-@ReceiveQty AS CartonRemainingQty,@LineQty-@LineReceived-@ReceiveQty AS LineRemainingQty,
        @Site AS SiteCode,@LotNo AS LotNo,@LotId AS MaterialLotId,@SourceSlotId AS SourceSlotId,
        @TargetSlotId AS TargetSlotId,@CartonQr AS CartonQrPayload
 FROM MES.FVN_ProductionOutputPalletVoucher v WHERE v.DistributionLineId=@LineId;
END;
GO
GO
/* Include direct cartons in scoped pending worklist without manufacturing pallet rows. */
DECLARE @WorkDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P'));
IF @WorkDef IS NULL THROW 67550,N'KhÃ´ng Ä‘á»c Ä‘Æ°á»£c WarehouseWorklist.',1;
IF CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)=0
BEGIN
    SET @WorkDef=REPLACE(@WorkDef,N'LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId',
        N'LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId OR (p.PalletId IS NULL AND c.DistributionLineId=v.DistributionLineId)');
    IF CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)=0
        THROW 67551,N'KhÃ´ng tÃ¬m tháº¥y Ä‘iá»ƒm ná»‘i carton trong WarehouseWorklist.',1;
    IF CHARINDEX(N'CREATE PROCEDURE',@WorkDef)>0
        SET @WorkDef=STUFF(@WorkDef,CHARINDEX(N'CREATE PROCEDURE',@WorkDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @WorkDef;
END;
GO
GO
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputReceiptStatus',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionOutputReceiptStatus;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputReceiptStatus
AS
SELECT v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.SiteCode,v.PartNo,v.CustomerNo,v.DestinationSlotId,
       sm.LocationNo AS DestinationLocation,l.DistributionLineId,l.Qty AS AllocatedQty,l.ReceivedQty AS LineReceivedQty,
       ct.CartonId,ct.PlannedQty AS CartonQty,ct.ReceivedQty AS CartonReceivedQty,h.ContainerCode,h.QrPayload AS CartonQrPayload,
       CONVERT(decimal(19,6),ct.PlannedQty-ct.ReceivedQty) AS CartonRemainingQty,l.LabelMode AS PackageMode
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly TO MES_Operator;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='394')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('394',N'Forward repair: production output carton direct-line schema and module compilation');
GO
