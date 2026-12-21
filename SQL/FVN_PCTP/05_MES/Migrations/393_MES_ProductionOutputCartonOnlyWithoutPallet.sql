/*
 Migration 393: CARTON-only production output without a synthetic PALLET HU.
 SQL Server 2016 RTM / compatibility 130.

 Legacy FULL/SINGLE packages and already-built pallet packages remain unchanged. New CARTON
 lines keep a non-label package header for idempotency/receipt metadata, but have no PALLET
 LabelId, no voucher QR, no MES.FVN_ProductionOutputPallet row, and cartons link directly to
 their DistributionLineId. Receipt scans may therefore use the carton FVN v3 QR directly.
 Apply after 392. Do not backfill or rewrite old package rows.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67500,N'Migration 393 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='392')
    THROW 67501,N'Cần migration 392 trước migration 393.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='393')
    THROW 67501,N'Migration 393 đã được ghi nhận; migration runner phải bỏ qua migration đã áp dụng.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
    THROW 67502,N'Thiếu cấu trúc/procedure output production nền (251/386).',1;
GO

/* ---------- 1. Schema: preserve old rows; make direct carton ownership explicit ---------- */
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'PackageMode') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD PackageMode varchar(10) NOT NULL
        CONSTRAINT DF_FVN_OutputVoucher_PackageMode DEFAULT('PALLET') WITH VALUES;
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'CK_FVN_OutputVoucher_PackageMode')
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher WITH CHECK ADD CONSTRAINT CK_FVN_OutputVoucher_PackageMode
        CHECK(PackageMode IN('PALLET','CARTON'));

IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'UQ_FVN_OutputPalletVoucher_Qr')
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher DROP CONSTRAINT UQ_FVN_OutputPalletVoucher_Qr;
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'CK_FVN_OutputPalletVoucher_Qty')
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher DROP CONSTRAINT CK_FVN_OutputPalletVoucher_Qty;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'QrPayload') IS NOT NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ALTER COLUMN QrPayload nvarchar(850) NULL;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'QtyPerPallet') IS NOT NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ALTER COLUMN QtyPerPallet int NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'UX_FVN_OutputVoucher_Qr_NonNull')
    CREATE UNIQUE INDEX UX_FVN_OutputVoucher_Qr_NonNull ON MES.FVN_ProductionOutputPalletVoucher(QrPayload) WHERE QrPayload IS NOT NULL;
ALTER TABLE MES.FVN_ProductionOutputPalletVoucher WITH CHECK ADD CONSTRAINT CK_FVN_OutputPalletVoucher_Qty
    CHECK(PlannedQty>0 AND QtyPerCarton>0 AND
          ((PackageMode='CARTON' AND QtyPerPallet IS NULL AND QrPayload IS NULL AND LabelId IS NULL) OR
           (PackageMode='PALLET' AND QtyPerPallet>0 AND QrPayload IS NOT NULL AND LabelId IS NOT NULL)));

IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine') AND name=N'CK_FVN_OutputDistributionLine_Qty')
    ALTER TABLE MES.FVN_ProductionOutputDistributionLine DROP CONSTRAINT CK_FVN_OutputDistributionLine_Qty;
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'QtyPerPallet') IS NOT NULL
 AND EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine') AND name=N'QtyPerPallet' AND is_nullable=0)
    ALTER TABLE MES.FVN_ProductionOutputDistributionLine ALTER COLUMN QtyPerPallet int NULL;
/* 391 stored the line quantity as a stand-in. Retire that marker while leaving existing pallet rows intact. */
UPDATE MES.FVN_ProductionOutputDistributionLine SET QtyPerPallet=NULL WHERE LabelMode='CARTON';
ALTER TABLE MES.FVN_ProductionOutputDistributionLine WITH CHECK ADD CONSTRAINT CK_FVN_OutputDistributionLine_Qty
    CHECK([LineNo]>0 AND Qty>0 AND QtyPerCarton BETWEEN 1 AND 9999 AND LabelMode IN('FULL','CARTON','SINGLE')
      AND ((LabelMode='CARTON' AND QtyPerPallet IS NULL) OR (LabelMode<>'CARTON' AND QtyPerPallet BETWEEN 1 AND 9999)));

IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'DistributionLineId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputCarton ADD DistributionLineId bigint NULL;
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'FK_FVN_OutputCarton_DistributionLine')
    ALTER TABLE MES.FVN_ProductionOutputCarton WITH CHECK ADD CONSTRAINT FK_FVN_OutputCarton_DistributionLine
        FOREIGN KEY(DistributionLineId) REFERENCES MES.FVN_ProductionOutputDistributionLine(DistributionLineId);
IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UQ_FVN_OutputCarton_No')
    ALTER TABLE MES.FVN_ProductionOutputCarton DROP CONSTRAINT UQ_FVN_OutputCarton_No;
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'CK_FVN_OutputCarton_Parent')
    ALTER TABLE MES.FVN_ProductionOutputCarton DROP CONSTRAINT CK_FVN_OutputCarton_Parent;
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'PalletId' AND is_nullable=0)
    ALTER TABLE MES.FVN_ProductionOutputCarton ALTER COLUMN PalletId bigint NULL;
ALTER TABLE MES.FVN_ProductionOutputCarton WITH CHECK ADD CONSTRAINT CK_FVN_OutputCarton_Parent
    CHECK((PalletId IS NOT NULL AND DistributionLineId IS NULL) OR (PalletId IS NULL AND DistributionLineId IS NOT NULL));
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UX_FVN_OutputCarton_PalletNo')
    CREATE UNIQUE INDEX UX_FVN_OutputCarton_PalletNo ON MES.FVN_ProductionOutputCarton(PalletId,CartonNo) WHERE PalletId IS NOT NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton') AND name=N'UX_FVN_OutputCarton_LineNo')
    CREATE UNIQUE INDEX UX_FVN_OutputCarton_LineNo ON MES.FVN_ProductionOutputCarton(DistributionLineId,CartonNo) WHERE DistributionLineId IS NOT NULL;
GO

/* 391 used Qty as a synthetic QtyPerPallet for CARTON. Keep the line truly pallet-free. */
DECLARE @SaveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save',N'P'));
DECLARE @SaveStart int,@SaveEnd int;
IF @SaveDef IS NULL THROW 67503,N'Không đọc được Distribution_Save.',1;
SET @SaveStart=CHARINDEX(N'UPDATE r SET QtyPerPallet=CASE WHEN r.Qty>9999',@SaveDef);
IF @SaveStart>0
BEGIN
    SET @SaveEnd=CHARINDEX(N';',@SaveDef,@SaveStart);
    IF @SaveEnd=0 THROW 67504,N'Không tìm thấy điểm kết thúc nhánh QtyPerPallet giả của 391.',1;
    SET @SaveDef=STUFF(@SaveDef,@SaveStart,@SaveEnd-@SaveStart+1,N'');
    IF CHARINDEX(N'CREATE PROCEDURE',@SaveDef)>0
        SET @SaveDef=STUFF(@SaveDef,CHARINDEX(N'CREATE PROCEDURE',@SaveDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @SaveDef;
END;

DECLARE @SaveLabelsDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels',N'P'));
IF @SaveLabelsDef IS NULL THROW 67505,N'Không đọc được Distribution_SaveWithLabels.',1;
IF CHARINDEX(N'QtyPerPallet=CASE WHEN j.LabelMode=''FULL'' THEN l.QtyPerPallet ELSE CONVERT(int,l.Qty) END',@SaveLabelsDef)>0
BEGIN
    SET @SaveLabelsDef=REPLACE(@SaveLabelsDef,
        N'QtyPerPallet=CASE WHEN j.LabelMode=''FULL'' THEN l.QtyPerPallet ELSE CONVERT(int,l.Qty) END',
        N'QtyPerPallet=CASE WHEN j.LabelMode=''CARTON'' THEN NULL WHEN j.LabelMode=''FULL'' THEN l.QtyPerPallet ELSE CONVERT(int,l.Qty) END');
    IF CHARINDEX(N'CREATE PROCEDURE',@SaveLabelsDef)>0
        SET @SaveLabelsDef=STUFF(@SaveLabelsDef,CHARINDEX(N'CREATE PROCEDURE',@SaveLabelsDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @SaveLabelsDef;
END;
GO

/* ---------- 2. Keep existing pallet implementations for old rows and FULL/SINGLE ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan_PalletLegacy393',N'P') IS NULL
BEGIN
    DECLARE @LegacyPlan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan',N'P'));
    IF @LegacyPlan IS NULL THROW 67506,N'Không đọc được PackagePlan 386.',1;
    SET @LegacyPlan=REPLACE(@LegacyPlan,N'MES.usp_FVN_ProductionOutput_PackagePlan',N'MES.usp_FVN_ProductionOutput_PackagePlan_PalletLegacy393');
    IF CHARINDEX(N'CREATE PROCEDURE',@LegacyPlan)>0
        SET @LegacyPlan=STUFF(@LegacyPlan,CHARINDEX(N'CREATE PROCEDURE',@LegacyPlan),LEN(N'CREATE PROCEDURE'),N'CREATE PROCEDURE');
    ELSE IF CHARINDEX(N'ALTER PROCEDURE',@LegacyPlan)>0
        SET @LegacyPlan=STUFF(@LegacyPlan,CHARINDEX(N'ALTER PROCEDURE',@LegacyPlan),LEN(N'ALTER PROCEDURE'),N'CREATE PROCEDURE');
    EXEC sys.sp_executesql @LegacyPlan;
END;
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild_PalletLegacy393',N'P') IS NULL
BEGIN
    DECLARE @LegacyBuild nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P'));
    IF @LegacyBuild IS NULL THROW 67507,N'Không đọc được PackageBuild 386.',1;
    SET @LegacyBuild=REPLACE(@LegacyBuild,N'MES.usp_FVN_ProductionOutput_PackageBuild',N'MES.usp_FVN_ProductionOutput_PackageBuild_PalletLegacy393');
    IF CHARINDEX(N'CREATE PROCEDURE',@LegacyBuild)>0
        SET @LegacyBuild=STUFF(@LegacyBuild,CHARINDEX(N'CREATE PROCEDURE',@LegacyBuild),LEN(N'CREATE PROCEDURE'),N'CREATE PROCEDURE');
    ELSE IF CHARINDEX(N'ALTER PROCEDURE',@LegacyBuild)>0
        SET @LegacyBuild=STUFF(@LegacyBuild,CHARINDEX(N'ALTER PROCEDURE',@LegacyBuild),LEN(N'ALTER PROCEDURE'),N'CREATE PROCEDURE');
    EXEC sys.sp_executesql @LegacyBuild;
END;
GO

/* PackagePlan branches before the legacy allocator. CARTON receives only CARTON identities. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackagePlan
    @DistributionLineId bigint,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @DistributionLineId IS NULL OR @DistributionLineId<=0 OR @ActorCode IS NULL
        THROW 67510,N'DistributionLineId và ActorCode là bắt buộc.',1;
    DECLARE @Mode varchar(10),@Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),
            @Qty decimal(19,6),@PerCarton int,@Uom nvarchar(20),@Handed datetime2(3),
            @CartonNo int=1,@Remaining decimal(19,6),@CartonQty decimal(19,6),
            @Key nvarchar(180),@LabelId varchar(36),@own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    SELECT @Mode=l.LabelMode,@Site=d.SiteCode,@Part=d.PartNo,@Qty=l.Qty,@PerCarton=l.QtyPerCarton,
           @Handed=d.HandedOverAtUtc,@LotNo=ml.LotNo,
           @Uom=LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20)
    FROM MES.FVN_ProductionOutputDistributionLine l
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo
    WHERE l.DistributionLineId=@DistributionLineId;
    IF @Mode IS NULL THROW 67511,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
    IF @Mode<>'CARTON'
    BEGIN
        EXEC MES.usp_FVN_ProductionOutput_PackagePlan_PalletLegacy393 @DistributionLineId,@ActorCode;
        RETURN;
    END;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher WHERE DistributionLineId=@DistributionLineId)
    BEGIN
        SELECT CAST(NULL AS nvarchar(180)) AS PlanKey,CAST(NULL AS varchar(36)) AS LabelId,
               CAST(NULL AS varchar(8)) AS LabelType,CAST(NULL AS varchar(10)) AS TargetKind,
               @Site AS SiteCode,@Part AS PartNo,@LotNo AS LotNo,CAST(NULL AS decimal(19,6)) AS Quantity,
               @Uom AS Uom,CAST(NULL AS int) AS PalletNo,CAST(NULL AS int) AS CartonNo WHERE 1=0;
        RETURN;
    END;
    IF @PerCarton IS NULL OR @PerCarton<=0 OR @Qty<=0 OR @LotNo IS NULL OR @Handed IS NULL
        THROW 67512,N'Package CARTON cần quy cách thùng, LOT và bàn giao hợp lệ.',1;
    IF CEILING(@Qty/CONVERT(decimal(19,6),@PerCarton))>5000
        THROW 67513,N'Quá 5000 tem thùng trong một dòng phân chia.',1;
    CREATE TABLE #Plan(Seq int IDENTITY(1,1),TargetKind varchar(10),LabelType varchar(8),PlanKey nvarchar(180),
        LabelId varchar(36),SiteCode nvarchar(30),PartNo nvarchar(100),LotNo nvarchar(120),Quantity decimal(19,6),
        Uom nvarchar(20),PalletNo int NULL,CartonNo int NOT NULL);
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;
        SET @Remaining=@Qty;
        WHILE @Remaining>0
        BEGIN
            SET @CartonQty=CASE WHEN @Remaining>@PerCarton THEN @PerCarton ELSE @Remaining END;
            SET @Key=N'OUTPKG-CARTON:'+CONVERT(nvarchar(20),@DistributionLineId)+N':C'+CONVERT(nvarchar(10),@CartonNo);
            SET @LabelId=NULL;
            EXEC MES.usp_FVN_Label_Allocate @SiteCode=@Site,@LabelCategory='FG',@LabelType='CARTON',
                 @IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@LabelId OUTPUT;
            INSERT #Plan(TargetKind,LabelType,PlanKey,LabelId,SiteCode,PartNo,LotNo,Quantity,Uom,CartonNo)
            VALUES('CARTON','CARTON',@Key,@LabelId,@Site,@Part,@LotNo,@CartonQty,@Uom,@CartonNo);
            SET @Remaining-=@CartonQty; SET @CartonNo+=1;
        END;
        IF @own=1 COMMIT TRANSACTION;
        SELECT PlanKey,LabelId,LabelType,TargetKind,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo FROM #Plan ORDER BY Seq;
    END TRY
    BEGIN CATCH
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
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
        THROW 67514,N'DistributionLineId, ActorCode và IdempotencyKey là bắt buộc.',1;
    DECLARE @Mode varchar(10),@ExistingId bigint,@ExistingKey nvarchar(180),@Site nvarchar(30),@Part nvarchar(100),
            @MaterialLotId bigint,@LotNo nvarchar(120),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100),
            @CustomerPartNo nvarchar(100),@SlotId int,@Qty decimal(19,6),@PerCarton int,@Handed datetime2(3),
            @RunNo int,@Uom nvarchar(20),@LineReceived decimal(19,6),@Remaining decimal(19,6),
            @CartonQty decimal(19,6),@CartonNo int=1,@HuId bigint,@HuLabelId varchar(36),@HuQr nvarchar(850),
            @Key nvarchar(180),@Expected int=0,@Got int=(SELECT COUNT(*) FROM @Labels),@VoucherNo nvarchar(100);
    SELECT @ExistingId=VoucherId,@ExistingKey=IdempotencyKey,@Mode=PackageMode
    FROM MES.FVN_ProductionOutputPalletVoucher WITH(UPDLOCK,HOLDLOCK) WHERE DistributionLineId=@DistributionLineId;
    IF @ExistingId IS NOT NULL
    BEGIN
        IF @ExistingKey<>@IdempotencyKey THROW 67515,N'Dòng phân chia đã được đóng gói bằng idempotency key khác.',1;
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
    IF @Mode IS NULL THROW 67516,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
    IF @Mode<>'CARTON'
    BEGIN
        EXEC MES.usp_FVN_ProductionOutput_PackageBuild_PalletLegacy393
             @DistributionLineId=@DistributionLineId,@ActorCode=@ActorCode,@IdempotencyKey=@IdempotencyKey,@Labels=@Labels;
        RETURN;
    END;
    IF @Handed IS NULL OR @Qty<=0 OR @PerCarton IS NULL OR @PerCarton<=0 OR @LotNo IS NULL
        THROW 67517,N'Chưa bàn giao hoặc thiếu quy cách carton/LOT; không thể tạo HU.',1;
    IF @LineReceived>0 THROW 67518,N'Không thể dựng lại package sau khi đã nhận một phần.',1;
    IF CEILING(@Qty/CONVERT(decimal(19,6),@PerCarton))<>@Got
        THROW 67519,N'Số QR thùng không khớp số lượng theo quy cách; lấy lại PackagePlan.',1;
    IF EXISTS(SELECT LabelId FROM @Labels GROUP BY LabelId HAVING COUNT(*)>1)
        THROW 67521,N'LabelId thùng bị lặp trong batch.',1;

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
                THROW 67522,N'Thiếu QR carton FVN v3 hoặc QR không khớp LabelId/LOT/Qty.',1;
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
        IF @Expected<>@Got THROW 67523,N'Số QR gửi lên không đúng số carton trong kế hoạch.',1;
        SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherNo=@VoucherNo ORDER BY CartonNo;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ---------- 3. Print/read model supports both pallet children and standalone cartons ---------- */
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputPackagePrint',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionOutputPackagePrint;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputPackagePrint
AS
SELECT v.VoucherId,v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.PackageStatus,
       v.SiteCode,v.PartNo,v.MaterialLotId,v.CustomerNo,cust.CustomerName,
       v.CatalogNo,v.CustomerPartNo,v.DestinationSlotId,sm.LocationNo AS DestinationLocation,
       v.PlannedQty AS VoucherQty,v.QtyPerCarton,v.QtyPerPallet,v.PackageMode,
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

/* Direct carton QR resolves only its own HU; legacy Pallet/Voucher QR still returns its old children. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt
    @SiteCode nvarchar(30),@PalletQr nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'');
    IF @SiteCode=N'' OR @PalletQr IS NULL THROW 67530,N'SiteCode và QR Pallet/carton là bắt buộc.',1;
    IF NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher v
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
        JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
        WHERE v.SiteCode=@SiteCode AND v.PackageStatus IN('READY_TO_PRINT','PRINTED') AND v.HandedOverAtUtc IS NOT NULL
          AND (p.QrPayload=@PalletQr OR (v.PackageMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr))
    ) THROW 67531,N'QR không thuộc pallet/carton đã bàn giao hợp lệ trong Site này.',1;

    SELECT v.VoucherNo AS [Phiếu],p.PalletNo AS [Pallet],p.QrPayload AS PalletQrPayload,
           sm.LocationNo AS [Kho nhận],wh.Name AS WarehouseName,v.PartNo AS [Mã SP],ml.LotNo AS [LOT],
           ct.CartonId,ct.CartonNo AS [Thùng],h.ContainerCode AS [Mã HU],h.QrPayload AS CartonQrPayload,
           h.HandlingUnitStatus AS [Trạng thái HU],lc.LifecycleState AS [Vòng đời HU],
           ct.PlannedQty AS [SL tem HU],ct.ReceivedQty AS [SL đã nhập],
           CONVERT(decimal(19,6),ct.PlannedQty-ct.ReceivedQty) AS RemainingQty,
           CONVERT(bit,CASE WHEN ct.ReceivedQty>=ct.PlannedQty THEN 1 ELSE 0 END) AS IsReceived,
           v.PackageMode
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
      AND (p.QrPayload=@PalletQr OR (v.PackageMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr))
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
 IF @SiteCode=N'' OR @PalletQr IS NULL THROW 67532,N'SiteCode và QR pallet/carton là bắt buộc.',1;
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
   AND (p.QrPayload=@PalletQr OR (v.PackageMode='CARTON' AND ct.PalletId IS NULL AND h.QrPayload=@PalletQr));
 IF ISNULL(@WarehouseCount,0)<>1 OR @WarehouseId IS NULL THROW 67533,N'QR phải được bàn giao duy nhất tới một kho FG hợp lệ.',1;
 IF NOT EXISTS
 (
   SELECT 1 FROM dbo.FVN_Slot a0 JOIN dbo.FVN_Rack ar ON ar.SiteCode=a0.SiteCode AND ar.RackId=a0.RackId
   JOIN dbo.FVN_SlotMesLocation am ON am.SiteCode=a0.SiteCode AND am.SlotId=a0.SlotId AND am.IsPrimary=1 AND am.IsActive=1
   JOIN dbo.FVN_InventoryAreaSlot aa ON aa.SiteCode=a0.SiteCode AND aa.SlotId=a0.SlotId AND aa.IsActive=1 AND aa.AreaCode='FG'
   JOIN MES.FVN_IfsInventoryLocation al ON al.SiteCode=am.SiteCode AND al.LocationNo=am.LocationNo AND al.IsActive=1
   WHERE a0.SiteCode=@SiteCode AND a0.IsActive=1 AND a0.SlotNumber=1 AND ar.IsActive=1 AND ar.RackName=N'A0' AND ar.WarehouseId=@WarehouseId
 ) THROW 67534,N'Kho FG đích chưa có A0 riêng đang hoạt động và được map Location.',1;
 SELECT s.SlotId,r.RackName+N' / Slot '+CONVERT(nvarchar(12),s.SlotNumber) AS SlotDisplay,
        CONVERT(bit,CASE WHEN r.RackName=N'A0' AND s.SlotNumber=1 THEN 1 ELSE 0 END) AS IsA0,
        sm.LocationNo AS [Kho nhận],w.Name AS WarehouseName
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

/* New receipt claim accepts a standalone FVN carton QR; old receipt claim stays unchanged for pallet packages. */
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
 IF @@TRANCOUNT=0 THROW 67540,N'ReceiptClaimCartonOnly phải chạy trong UnitOfWork transaction cùng MOVE và ReceiptComplete.',1;
 IF @SiteCode=N'' OR @CartonQr IS NULL OR @ReceiveQty IS NULL OR @ReceiveQty<=0 OR @ReceiveQty<>ROUND(@ReceiveQty,0)
   OR @ActorCode IS NULL OR @IdempotencyKey IS NULL OR @TargetSlotId IS NULL OR @TargetSlotId<=0
   THROW 67541,N'Site, QR thùng, Qty, Actor, idempotency và Slot nhận là bắt buộc.',1;
 DECLARE @ReceiptId bigint;
 SELECT @ReceiptId=ReceiptId FROM MES.FVN_ProductionOutputReceipt WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey;
 IF @ReceiptId IS NOT NULL
 BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt r
       JOIN MES.FVN_ProductionOutputCarton c ON c.CartonId=r.CartonId AND c.PalletId IS NULL
       JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=c.DistributionLineId AND v.PackageMode='CARTON'
       JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
       WHERE r.ReceiptId=@ReceiptId AND r.Qty=@ReceiveQty AND h.QrPayload=@CartonQr AND v.SiteCode=@SiteCode
         AND COALESCE(r.DestinationSlotId,v.DestinationSlotId)=@TargetSlotId AND r.ReceiptStatus='POSTED')
       THROW 67542,N'IdempotencyKey đã dùng cho QR/Qty/Slot khác hoặc receipt chưa POSTED.',1;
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
 WHERE v.SiteCode=@SiteCode AND v.PackageMode='CARTON' AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
   AND v.HandedOverAtUtc IS NOT NULL AND h.QrPayload=@CartonQr;
 IF @LineId IS NULL OR @HuStatus<>'SEALED' THROW 67543,N'Không tìm thấy carton-only HU đã bàn giao/SEALED trong Site.',1;
 IF @ReceiveQty>@CartonQty-@CartonReceived OR @ReceiveQty>@LineQty-@LineReceived
   THROW 67544,N'Số lượng nhận vượt số lượng còn lại của thùng hoặc dòng phân chia.',1;
 IF @SourceSlotId IS NULL OR @AssignedSlotId IS NULL OR @LotNo IS NULL
   THROW 67545,N'Thiếu LOT hoặc Slot bàn giao để nhận carton.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation sm JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
   WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@SourceSlotId AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='WIP')
   THROW 67546,N'Slot nguồn không còn là Slot WIP hợp lệ.',1;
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
   THROW 67547,N'Slot nhận phải thuộc đúng kho FG đã bàn giao và có Location IFS hoạt động.',1;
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

/* Include direct cartons in scoped pending worklist without manufacturing pallet rows. */
DECLARE @WorkDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_WarehouseWorklist',N'P'));
IF @WorkDef IS NULL THROW 67550,N'Không đọc được WarehouseWorklist.',1;
IF CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)=0
BEGIN
    SET @WorkDef=REPLACE(@WorkDef,N'LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId',
        N'LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId OR (p.PalletId IS NULL AND c.DistributionLineId=v.DistributionLineId)');
    IF CHARINDEX(N'c.DistributionLineId=v.DistributionLineId',@WorkDef)=0
        THROW 67551,N'Không tìm thấy điểm nối carton trong WarehouseWorklist.',1;
    IF CHARINDEX(N'CREATE PROCEDURE',@WorkDef)>0
        SET @WorkDef=STUFF(@WorkDef,CHARINDEX(N'CREATE PROCEDURE',@WorkDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @WorkDef;
END;
GO

/* Receipt status retains legacy pallet joins and exposes standalone carton receipts too. */
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputReceiptStatus',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ProductionOutputReceiptStatus;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputReceiptStatus
AS
SELECT v.VoucherNo,v.QrPayload AS VoucherQrPayload,v.SiteCode,v.PartNo,v.CustomerNo,v.DestinationSlotId,
       sm.LocationNo AS DestinationLocation,l.DistributionLineId,l.Qty AS AllocatedQty,l.ReceivedQty AS LineReceivedQty,
       ct.CartonId,ct.PlannedQty AS CartonQty,ct.ReceivedQty AS CartonReceivedQty,h.ContainerCode,h.QrPayload AS CartonQrPayload,
       CONVERT(decimal(19,6),ct.PlannedQty-ct.ReceivedQty) AS CartonRemainingQty,v.PackageMode
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId OR (p.PalletId IS NULL AND ct.DistributionLineId=v.DistributionLineId)
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
 AND hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo AND hc.PackedQty=ct.PlannedQty
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly TO MES_Operator;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='393')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('393',N'Production output CARTON-only package and direct carton HU receiving without pallet identity');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='393';
GO
