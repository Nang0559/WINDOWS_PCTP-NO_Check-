/* 386 - Chuẩn hóa đóng gói đầu ra sản xuất (PackagePlan + PackageBuild v3) và dọn tham chiếu FVN_ComponentLotLabelHistory trong LabelPrint_Request.
   Khớp trực tiếp C#: FormProductionOutputDistribution.cs (PackagePlan + PackageBuild @Labels MES.tt_FVN_LabelQr).
   1. Bổ sung LabelId (varchar(36) BIN2, NULL, filtered unique, FK -> MES.FVN_LabelIdentity) và bảo đảm QrPayload nvarchar(850)
      cho MES.FVN_ProductionOutputPalletVoucher và MES.FVN_ProductionOutputPallet.
   2. Tạo MES.usp_FVN_ProductionOutput_PackagePlan(@DistributionLineId, @ActorCode):
      - Kiểm handover (HandedOverAtUtc IS NOT NULL, migration 319).
      - Bảo toàn RunNo, LocationNo, sp_getapplock('PKGNO|...'), PalletOffset đánh số nối tiếp (migration 335).
      - Cấp LabelId idempotent (FG/PALLET cho voucher + pallet, FG/CARTON cho từng thùng).
      - Trả cột: PlanKey, LabelId, LabelType, TargetKind, SiteCode, PartNo, LotNo, Quantity, Uom, PalletNo, CartonNo.
   3. Viết lại MES.usp_FVN_ProductionOutput_PackageBuild(@DistributionLineId, @ActorCode, @IdempotencyKey, @Labels MES.tt_FVN_LabelQr READONLY):
      - Không còn FVN-PALLET: / FVN-PALLET-UNIT: và không còn gọi chữ ký cũ usp_FVN_HandlingUnit_Create.
      - Đối chiếu từng QR v3 (voucher, pallet, thùng) qua MES.ufn_FVN_QrV3SingleLotMatches trước khi tạo dữ liệu.
      - Gọi chữ ký v3 MES.usp_FVN_HandlingUnit_Create(@LabelId, @QrPayload OUTPUT).
   4. Nới tham số @QrPayload của MES.usp_FVN_ProductionOutput_VoucherCartons lên nvarchar(850).
   5. Gỡ kiểm tra bảng cũ MES.FVN_ComponentLotLabelHistory khỏi MES.usp_FVN_LabelPrint_Request (trên định nghĩa live; lệch mốc = THROW).
   Sao lưu toàn bộ định nghĩa trước khi sửa vào MES.FVN_Backup386 (Rollback: Rollback/386_ROLLBACK.sql).
   SQL Server 2016 SP1 (compat >= 130). Yêu cầu 374, 375, 378, 381, 383, 384. CHƯA chạy thử trên SQL Server.
   Dải mã lỗi: 67000-67099. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67000,N'Migration 386 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('374','375','378','381','383','384'))<>6
    THROW 67001,N'Cần migrations 374, 375, 378, 381, 383 và 384 trước 386.',1;
IF (SELECT compatibility_level FROM sys.databases WHERE name=DB_NAME())<130
    THROW 67002,N'Cần compatibility level >= 130.',1;
GO

/* ---------- Sao lưu định nghĩa gốc ---------- */
IF OBJECT_ID(N'MES.FVN_Backup386',N'U') IS NULL
    CREATE TABLE MES.FVN_Backup386
    (
        ObjectName nvarchar(300) NOT NULL CONSTRAINT PK_FVN_Backup386 PRIMARY KEY,
        ObjectKind nvarchar(12) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,
        SavedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Backup386_At DEFAULT SYSUTCDATETIME()
    );
GO
DECLARE @B386 TABLE(Name nvarchar(300),Kind nvarchar(12));
INSERT @B386 VALUES
    (N'MES.usp_FVN_ProductionOutput_PackageBuild',N'proc'),
    (N'MES.usp_FVN_ProductionOutput_VoucherCartons',N'proc'),
    (N'MES.usp_FVN_LabelPrint_Request',N'proc');
INSERT MES.FVN_Backup386(ObjectName,ObjectKind,DefinitionBefore)
SELECT b.Name,b.Kind,OBJECT_DEFINITION(OBJECT_ID(b.Name))
FROM @B386 b
WHERE OBJECT_ID(b.Name) IS NOT NULL
  AND OBJECT_DEFINITION(OBJECT_ID(b.Name)) IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_Backup386 x WHERE x.ObjectName=b.Name);
GO

/* ---------- 1. Cột LabelId và độ rộng QrPayload trên bảng Voucher/Pallet ---------- */
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'LabelId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL;
IF COL_LENGTH(N'MES.FVN_ProductionOutputPallet',N'LabelId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPallet ADD LabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_OutputVoucher_LabelIdentity')
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher WITH CHECK ADD CONSTRAINT FK_FVN_OutputVoucher_LabelIdentity
        FOREIGN KEY(LabelId) REFERENCES MES.FVN_LabelIdentity(LabelId);
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_OutputPallet_LabelIdentity')
    ALTER TABLE MES.FVN_ProductionOutputPallet WITH CHECK ADD CONSTRAINT FK_FVN_OutputPallet_LabelIdentity
        FOREIGN KEY(LabelId) REFERENCES MES.FVN_LabelIdentity(LabelId);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_OutputVoucher_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher'))
    CREATE UNIQUE INDEX UX_FVN_OutputVoucher_LabelId ON MES.FVN_ProductionOutputPalletVoucher(LabelId) WHERE LabelId IS NOT NULL;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_OutputPallet_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPallet'))
    CREATE UNIQUE INDEX UX_FVN_OutputPallet_LabelId ON MES.FVN_ProductionOutputPallet(LabelId) WHERE LabelId IS NOT NULL;
GO

/* Phòng hờ nếu 375 chưa nới được QrPayload lên nvarchar(850) */
DECLARE @vLen int=(SELECT max_length FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher') AND name=N'QrPayload');
IF @vLen IS NOT NULL AND @vLen<>-1 AND @vLen<1700
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ALTER COLUMN QrPayload nvarchar(850) NOT NULL;
DECLARE @pLen int=(SELECT max_length FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputPallet') AND name=N'QrPayload');
IF @pLen IS NOT NULL AND @pLen<>-1 AND @pLen<1700
    ALTER TABLE MES.FVN_ProductionOutputPallet ALTER COLUMN QrPayload nvarchar(850) NOT NULL;
GO

/* ---------- 2. PackagePlan: lập kế hoạch và cấp LabelId idempotent cho voucher + pallet + từng thùng ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackagePlan',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PackagePlan AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackagePlan
    @DistributionLineId bigint,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @DistributionLineId IS NULL OR @DistributionLineId<=0 OR @ActorCode IS NULL
        THROW 67010,N'DistributionLineId và ActorCode là bắt buộc.',1;

    CREATE TABLE #Plan
    (
        Seq int IDENTITY(1,1) NOT NULL PRIMARY KEY,
        TargetKind varchar(10) NOT NULL,   -- VOUCHER | PALLET | CARTON
        LabelType varchar(8) NOT NULL,     -- PALLET | CARTON
        PlanKey nvarchar(180) NOT NULL,
        LabelId varchar(36) NULL,
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        LotNo nvarchar(120) NOT NULL,
        Quantity decimal(19,6) NOT NULL,
        Uom nvarchar(20) NOT NULL,
        PalletNo int NULL,
        CartonNo int NULL
    );

    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;

        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher WITH(UPDLOCK,HOLDLOCK) WHERE DistributionLineId=@DistributionLineId)
        BEGIN
            IF @own=1 COMMIT TRANSACTION;
            SELECT PlanKey,LabelId,LabelType,TargetKind,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo FROM #Plan ORDER BY Seq;
            RETURN;
        END;

        DECLARE @DistributionId bigint,@Site nvarchar(30),@Part nvarchar(100),@MaterialLotId bigint,
                @LotNo nvarchar(120),@CustomerNo nvarchar(30),@DestinationSlotId int,@Qty decimal(19,6),
                @QtyPerCarton int,@QtyPerPallet int,@HandedOverAt datetime2(3),@Uom nvarchar(20),
                @LocationNo nvarchar(100),@PalletOffset int,@PalletCount int,@PalletIdx int,@PalletNo int,
                @TotalRemaining decimal(19,6),@PalletQty decimal(19,6),@PalletRemaining decimal(19,6),
                @CartonQty decimal(19,6),@CartonNo int,@LockName nvarchar(255),@LockResult int,
                @Key nvarchar(180),@LblId varchar(36);

        SELECT @DistributionId=d.DistributionId,@Site=d.SiteCode,@Part=d.PartNo,
               @MaterialLotId=d.MaterialLotId,@LotNo=ml.LotNo,@CustomerNo=l.CustomerNo,
               @DestinationSlotId=l.DestinationSlotId,@Qty=l.Qty,
               @QtyPerCarton=l.QtyPerCarton,@QtyPerPallet=l.QtyPerPallet,
               @HandedOverAt=d.HandedOverAtUtc,
               @Uom=LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20)
        FROM MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
          ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
        LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo
        WHERE l.DistributionLineId=@DistributionLineId;

        IF @DistributionId IS NULL
            THROW 58304,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
        IF @HandedOverAt IS NULL
            THROW 61835,N'Chưa xác nhận bàn giao thành phẩm cho kho; chưa được lập kế hoạch tem thùng/pallet.',1;
        IF @Qty<=0 OR @QtyPerCarton<=0 OR @QtyPerPallet<=0 OR @LotNo IS NULL
            THROW 58305,N'Số lượng, pack spec hoặc MaterialLot chưa hợp lệ.',1;

        SELECT @LocationNo=sm.LocationNo FROM dbo.FVN_SlotMesLocation sm
        WHERE sm.SiteCode=@Site AND sm.SlotId=@DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1;
        IF @LocationNo IS NULL
            THROW 59530,N'Slot đích chưa map Location nhận hàng; không thể đánh số Pallet nối tiếp.',1;

        SET @LockName=N'PKGNO|'+@Site+N'|'+CONVERT(nvarchar(30),@MaterialLotId)+N'|'+ISNULL(@CustomerNo,N'')+N'|'+@LocationNo;
        EXEC @LockResult=sp_getapplock @Resource=@LockName,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @LockResult<0
            THROW 59531,N'Không khóa được dãy số Pallet của LOT; thử lại.',1;

        SELECT @PalletOffset=ISNULL(MAX(p.PalletNo),0)
        FROM MES.FVN_ProductionOutputPalletVoucher v2
        JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v2.VoucherId
        JOIN dbo.FVN_SlotMesLocation sm2 ON sm2.SiteCode=v2.SiteCode AND sm2.SlotId=v2.DestinationSlotId
             AND sm2.IsPrimary=1 AND sm2.IsActive=1
        WHERE v2.SiteCode=@Site AND v2.MaterialLotId=@MaterialLotId
          AND v2.PackageStatus<>'CANCELLED'
          AND ISNULL(v2.CustomerNo,N'')=ISNULL(@CustomerNo,N'')
          AND sm2.LocationNo=@LocationNo;

        /* 1. Tem voucher (PALLET) */
        SET @Key=N'OUTPKG-VOUCHER:'+CONVERT(nvarchar(20),@DistributionLineId);
        EXEC MES.usp_FVN_Label_Allocate @SiteCode=@Site,@LabelCategory='FG',@LabelType='PALLET',
             @IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@LblId OUTPUT;
        INSERT #Plan(TargetKind,LabelType,PlanKey,LabelId,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo)
        VALUES('VOUCHER','PALLET',@Key,@LblId,@Site,@Part,@LotNo,@Qty,@Uom,NULL,NULL);

        /* 2. Tem từng pallet + từng thùng */
        SET @PalletCount=CONVERT(int,CEILING(@Qty/CONVERT(decimal(19,6),@QtyPerPallet)));
        SET @PalletIdx=1;
        SET @TotalRemaining=@Qty;
        WHILE @PalletIdx<=@PalletCount AND @TotalRemaining>0
        BEGIN
            SET @PalletNo=@PalletOffset+@PalletIdx;
            SET @PalletQty=CASE WHEN @TotalRemaining>@QtyPerPallet THEN @QtyPerPallet ELSE @TotalRemaining END;
            SET @Key=N'OUTPKG-PALLET:'+CONVERT(nvarchar(20),@DistributionLineId)+N':P'+CONVERT(nvarchar(10),@PalletNo);
            EXEC MES.usp_FVN_Label_Allocate @SiteCode=@Site,@LabelCategory='FG',@LabelType='PALLET',
                 @IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@LblId OUTPUT;
            INSERT #Plan(TargetKind,LabelType,PlanKey,LabelId,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo)
            VALUES('PALLET','PALLET',@Key,@LblId,@Site,@Part,@LotNo,@PalletQty,@Uom,@PalletNo,NULL);

            SET @PalletRemaining=@PalletQty;
            SET @CartonNo=1;
            WHILE @PalletRemaining>0
            BEGIN
                SET @CartonQty=CASE WHEN @PalletRemaining>@QtyPerCarton THEN @QtyPerCarton ELSE @PalletRemaining END;
                SET @Key=N'OUTPKG-LINE:'+CONVERT(nvarchar(20),@DistributionLineId)+N':P'+CONVERT(nvarchar(10),@PalletNo)+N':C'+CONVERT(nvarchar(10),@CartonNo);
                EXEC MES.usp_FVN_Label_Allocate @SiteCode=@Site,@LabelCategory='FG',@LabelType='CARTON',
                     @IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@LblId OUTPUT;
                INSERT #Plan(TargetKind,LabelType,PlanKey,LabelId,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo)
                VALUES('CARTON','CARTON',@Key,@LblId,@Site,@Part,@LotNo,@CartonQty,@Uom,@PalletNo,@CartonNo);

                SET @PalletRemaining-=@CartonQty;
                SET @TotalRemaining-=@CartonQty;
                SET @CartonNo+=1;
            END;
            SET @PalletIdx+=1;
        END;

        IF @TotalRemaining<>0
            THROW 58307,N'Không phân bổ hết số lượng vào carton/pallet; transaction đã bị hủy.',1;

        IF @own=1 COMMIT TRANSACTION;
        SELECT PlanKey,LabelId,LabelType,TargetKind,SiteCode,PartNo,LotNo,Quantity,Uom,PalletNo,CartonNo FROM #Plan ORDER BY Seq;
    END TRY
    BEGIN CATCH
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ---------- 3. PackageBuild v3: nhận @Labels MES.tt_FVN_LabelQr, kiểm QR v3, gọi HandlingUnit_Create v3 ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackageBuild
    @DistributionLineId bigint,
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(180),
    @Labels MES.tt_FVN_LabelQr READONLY
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @DistributionLineId IS NULL OR @DistributionLineId<=0 OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 58303,N'DistributionLineId, ActorCode và IdempotencyKey là bắt buộc.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @DistributionId bigint,@Site nvarchar(30),@Part nvarchar(100),@MaterialLotId bigint,
                @LotNo nvarchar(120),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100),
                @CustomerPartNo nvarchar(100),@DestinationSlotId int,@Qty decimal(19,6),
                @QtyPerCarton int,@QtyPerPallet int,@ExistingVoucherId bigint,
                @VoucherId bigint,@VoucherNo nvarchar(100),@VoucherLabelId varchar(36),@VoucherQr nvarchar(850),
                @ExistingKey nvarchar(180),@PalletCount int,@PalletNo int,@PalletId bigint,@PalletQty decimal(19,6),
                @PalletLabelId varchar(36),@PalletQr nvarchar(850),
                @PalletRemaining decimal(19,6),@TotalRemaining decimal(19,6),
                @CartonQty decimal(19,6),@CartonNo int,@HuId bigint,@HuLabelId varchar(36),@HuQr nvarchar(850),
                @RunNo int,@LocationNo nvarchar(100),@PalletOffset int,@PalletIdx int,
                @LockName nvarchar(255),@LockResult int,@HandedOverAt datetime2(3),@Uom nvarchar(20),
                @Key nvarchar(180),@ExpectedCount int=0,@GotCount int=(SELECT COUNT(*) FROM @Labels);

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
               @QtyPerCarton=l.QtyPerCarton,@QtyPerPallet=l.QtyPerPallet,
               @RunNo=ISNULL(s.RunNo,1),@HandedOverAt=d.HandedOverAtUtc,
               @Uom=LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20)
        FROM MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
          ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
        LEFT JOIN MES.FVN_ProductionOutputSupplement s ON s.SupplementId=d.SupplementId
        LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo
        WHERE l.DistributionLineId=@DistributionLineId;

        IF @DistributionId IS NULL
            THROW 58304,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
        IF @HandedOverAt IS NULL
            THROW 61835,N'Chưa xác nhận bàn giao thành phẩm cho kho; chưa được tạo package/tem.',1;
        IF @Qty<=0 OR @QtyPerCarton<=0 OR @QtyPerPallet<=0 OR @LotNo IS NULL
            THROW 58305,N'Số lượng, pack spec hoặc MaterialLot chưa hợp lệ.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine
                  WHERE DistributionLineId=@DistributionLineId AND ReceivedQty>0)
            THROW 58306,N'Không thể tạo lại package sau khi đã có nhận kho.',1;

        SELECT @LocationNo=sm.LocationNo FROM dbo.FVN_SlotMesLocation sm
        WHERE sm.SiteCode=@Site AND sm.SlotId=@DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1;
        IF @LocationNo IS NULL
            THROW 59530,N'Slot đích chưa map Location nhận hàng; không thể đánh số Pallet nối tiếp.',1;

        SET @LockName=N'PKGNO|'+@Site+N'|'+CONVERT(nvarchar(30),@MaterialLotId)+N'|'+ISNULL(@CustomerNo,N'')+N'|'+@LocationNo;
        EXEC @LockResult=sp_getapplock @Resource=@LockName,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @LockResult<0
            THROW 59531,N'Không khóa được dãy số Pallet của LOT; thử lại.',1;

        SELECT @PalletOffset=ISNULL(MAX(p.PalletNo),0)
        FROM MES.FVN_ProductionOutputPalletVoucher v2
        JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v2.VoucherId
        JOIN dbo.FVN_SlotMesLocation sm2 ON sm2.SiteCode=v2.SiteCode AND sm2.SlotId=v2.DestinationSlotId
             AND sm2.IsPrimary=1 AND sm2.IsActive=1
        WHERE v2.SiteCode=@Site AND v2.MaterialLotId=@MaterialLotId
          AND v2.PackageStatus<>'CANCELLED'
          AND ISNULL(v2.CustomerNo,N'')=ISNULL(@CustomerNo,N'')
          AND sm2.LocationNo=@LocationNo;

        /* Xác thực voucher label (FG/PALLET) */
        SET @Key=N'OUTPKG-VOUCHER:'+CONVERT(nvarchar(20),@DistributionLineId);
        SELECT @VoucherLabelId=LabelId FROM MES.FVN_LabelIdentity
        WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory='FG' AND LabelType='PALLET';
        IF @VoucherLabelId IS NULL
            THROW 67020,N'Chưa cấp LabelId cho phiếu pallet: gọi MES.usp_FVN_ProductionOutput_PackagePlan trước.',1;
        SELECT @VoucherQr=QrPayload FROM @Labels WHERE LabelId=@VoucherLabelId;
        IF @VoucherQr IS NULL OR MES.ufn_FVN_QrV3SingleLotMatches(@VoucherQr,@VoucherLabelId,'FG','PALLET',@Site,@Part,@LotNo,@Qty,@Uom)=0
            THROW 67021,N'QR phiếu pallet không hợp lệ hoặc không khớp kế hoạch (FVN v3 FG/PALLET).',1;
        SET @ExpectedCount+=1;

        SET @VoucherNo=N'FG-'+@Site+N'-'+CONVERT(nvarchar(30),@DistributionId)+N'-'+CONVERT(nvarchar(12),@DistributionLineId);
        INSERT MES.FVN_ProductionOutputPalletVoucher
            (DistributionLineId,VoucherNo,QrPayload,LabelId,SiteCode,PartNo,MaterialLotId,CustomerNo,
             CatalogNo,CustomerPartNo,DestinationSlotId,PlannedQty,QtyPerCarton,QtyPerPallet,IdempotencyKey,CreatedBy,RunNo)
        VALUES
            (@DistributionLineId,@VoucherNo,@VoucherQr,@VoucherLabelId,@Site,@Part,@MaterialLotId,@CustomerNo,
             @CatalogNo,@CustomerPartNo,@DestinationSlotId,@Qty,@QtyPerCarton,@QtyPerPallet,@IdempotencyKey,@ActorCode,@RunNo);
        SET @VoucherId=SCOPE_IDENTITY();

        SET @PalletCount=CONVERT(int,CEILING(@Qty/CONVERT(decimal(19,6),@QtyPerPallet)));
        SET @PalletIdx=1;
        SET @TotalRemaining=@Qty;

        WHILE @PalletIdx<=@PalletCount AND @TotalRemaining>0
        BEGIN
            SET @PalletNo=@PalletOffset+@PalletIdx;
            SET @PalletQty=CASE WHEN @TotalRemaining>@QtyPerPallet THEN @QtyPerPallet ELSE @TotalRemaining END;
            SET @Key=N'OUTPKG-PALLET:'+CONVERT(nvarchar(20),@DistributionLineId)+N':P'+CONVERT(nvarchar(10),@PalletNo);
            SELECT @PalletLabelId=LabelId FROM MES.FVN_LabelIdentity
            WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory='FG' AND LabelType='PALLET';
            IF @PalletLabelId IS NULL
                THROW 67022,N'Chưa cấp LabelId cho pallet: gọi MES.usp_FVN_ProductionOutput_PackagePlan trước.',1;
            SELECT @PalletQr=QrPayload FROM @Labels WHERE LabelId=@PalletLabelId;
            IF @PalletQr IS NULL OR MES.ufn_FVN_QrV3SingleLotMatches(@PalletQr,@PalletLabelId,'FG','PALLET',@Site,@Part,@LotNo,@PalletQty,@Uom)=0
                THROW 67023,N'QR pallet không hợp lệ hoặc không khớp kế hoạch (FVN v3 FG/PALLET).',1;
            SET @ExpectedCount+=1;

            INSERT MES.FVN_ProductionOutputPallet(VoucherId,PalletNo,QrPayload,LabelId,PlannedQty)
            VALUES(@VoucherId,@PalletNo,@PalletQr,@PalletLabelId,@PalletQty);
            SET @PalletId=SCOPE_IDENTITY();
            SET @PalletRemaining=@PalletQty;
            SET @CartonNo=1;

            WHILE @PalletRemaining>0
            BEGIN
                SET @CartonQty=CASE WHEN @PalletRemaining>@QtyPerCarton THEN @QtyPerCarton ELSE @PalletRemaining END;
                SET @Key=N'OUTPKG-LINE:'+CONVERT(nvarchar(20),@DistributionLineId)+N':P'+CONVERT(nvarchar(10),@PalletNo)+N':C'+CONVERT(nvarchar(10),@CartonNo);
                SELECT @HuLabelId=LabelId FROM MES.FVN_LabelIdentity
                WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory='FG' AND LabelType='CARTON';
                IF @HuLabelId IS NULL
                    THROW 67024,N'Chưa cấp LabelId cho thùng: gọi MES.usp_FVN_ProductionOutput_PackagePlan trước.',1;
                SELECT @HuQr=QrPayload FROM @Labels WHERE LabelId=@HuLabelId;
                IF @HuQr IS NULL OR MES.ufn_FVN_QrV3SingleLotMatches(@HuQr,@HuLabelId,'FG','CARTON',@Site,@Part,@LotNo,@CartonQty,@Uom)=0
                    THROW 67025,N'QR thùng không hợp lệ hoặc không khớp kế hoạch (FVN v3 FG/CARTON).',1;
                SET @ExpectedCount+=1;

                SET @HuId=NULL;
                EXEC MES.usp_FVN_HandlingUnit_Create
                    @SiteCode=@Site,@HandlingUnitType='BOX',@CreatedBy=@ActorCode,
                    @LabelId=@HuLabelId,@HandlingUnitId=@HuId OUTPUT,@QrPayload=@HuQr OUTPUT;
                EXEC MES.usp_FVN_HandlingUnit_AddLot
                    @HandlingUnitId=@HuId,@MaterialLotId=@MaterialLotId,@PackedQty=@CartonQty,@Actor=@ActorCode;
                EXEC MES.usp_FVN_HandlingUnit_Seal @HandlingUnitId=@HuId,@Actor=@ActorCode;

                INSERT MES.FVN_ProductionOutputCarton(PalletId,HandlingUnitId,CartonNo,PlannedQty)
                VALUES(@PalletId,@HuId,@CartonNo,@CartonQty);

                SET @PalletRemaining-=@CartonQty;
                SET @TotalRemaining-=@CartonQty;
                SET @CartonNo+=1;
            END;
            SET @PalletIdx+=1;
        END;

        IF @TotalRemaining<>0
            THROW 58307,N'Không phân bổ hết số lượng vào carton/pallet; transaction đã bị hủy.',1;
        IF @GotCount<>@ExpectedCount
            THROW 67026,N'Số lượng QR gửi lên khác số tem trong kế hoạch (lấy lại PackagePlan rồi thử lại).',1;

        SELECT * FROM MES.vw_FVN_ProductionOutputPackagePrint WHERE VoucherId=@VoucherId
            ORDER BY PalletNo,CartonNo;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ---------- 4. Nới tham số @QrPayload của VoucherCartons lên 850 ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_VoucherCartons',N'P') IS NOT NULL
    EXEC(N'ALTER PROCEDURE MES.usp_FVN_ProductionOutput_VoucherCartons
        @SiteCode nvarchar(30),@QrPayload nvarchar(850)
    AS
    BEGIN
        SET NOCOUNT ON;
        SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'''');
        DECLARE @VoucherId bigint;
        SELECT @VoucherId=v.VoucherId FROM MES.FVN_ProductionOutputPalletVoucher v
        WHERE v.SiteCode=@SiteCode AND v.PackageStatus<>''CANCELLED''
          AND (v.QrPayload=@QrPayload OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet p
               WHERE p.VoucherId=v.VoucherId AND p.QrPayload=@QrPayload));
        IF @VoucherId IS NULL THROW 58611,N''Không tìm thấy phiếu của QR này trong Site.'',1;
        SELECT p.PalletNo AS [Pallet],c.CartonNo AS [Thùng],h.ContainerCode AS [Mã thùng],
               c.PlannedQty AS [Số lượng],c.ReceivedQty AS [Đã nhận],c.PlannedQty-c.ReceivedQty AS [Còn thiếu],
               v.VoucherNo AS [Phiếu],
               CASE WHEN v.CustomerNo IS NULL THEN N''Kho chung''
                    ELSE v.CustomerNo+ISNULL(N'' - ''+cu.CustomerName,N'''') END AS [Khách hàng],
               v.PartNo AS [Part],sm.LocationNo AS [Kho nhận],
               CAST(CASE WHEN v.HandedOverAtUtc IS NULL THEN 0 ELSE 1 END AS bit) AS [Đã bàn giao]
        FROM MES.FVN_ProductionOutputPallet p
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
        LEFT JOIN IFS.FVN_Customer cu ON cu.CustomerNo=v.CustomerNo
        LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1
        JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
        WHERE p.VoucherId=@VoucherId
        ORDER BY p.PalletNo,c.CartonNo;
    END;');
GO

/* ---------- 5. Gỡ tham chiếu FVN_ComponentLotLabelHistory khỏi LabelPrint_Request (trên bản live) ---------- */
DECLARE @L386 nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LabelPrint_Request',N'P'));
IF @L386 IS NOT NULL AND CHARINDEX(N'FVN_ComponentLotLabelHistory',@L386)>0
BEGIN
    DECLARE @lp386 int=CHARINDEX(N'DECLARE @LegacyPrinted bit=0;',@L386),@s386 int,@e386 int;
    IF @lp386=0 THROW 67029,N'Lệch mốc DECLARE @LegacyPrinted trong LabelPrint_Request.',1;
    SET @s386=CHARINDEX(N'IF @LabelSubjectType=''HU''',@L386,@lp386);
    IF @s386=0 THROW 67030,N'Lệch mốc IF @LabelSubjectType=HU sau @LegacyPrinted trong LabelPrint_Request.',1;
    SET @e386=CHARINDEX(N'SET @LegacyPrinted=1;',@L386,@s386);
    IF @e386=0 THROW 67031,N'Lệch mốc SET @LegacyPrinted=1; trong LabelPrint_Request.',1;
    SET @L386=STUFF(@L386,@s386,(@e386+LEN(N'SET @LegacyPrinted=1;'))-@s386,N'');
    IF CHARINDEX(N'FVN_ComponentLotLabelHistory',@L386)>0
        THROW 67032,N'LabelPrint_Request vẫn còn tham chiếu FVN_ComponentLotLabelHistory sau khi cắt.',1;
    DECLARE @u386 nvarchar(max)=UPPER(@L386),@p386 int=1,@q386 int,@f386 int=0;
    WHILE 1=1
    BEGIN
        SET @p386=CHARINDEX(N'CREATE',@u386,@p386);
        IF @p386=0 BREAK;
        SET @q386=@p386+6;
        WHILE SUBSTRING(@u386,@q386,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q386+=1;
        IF SUBSTRING(@u386,@q386,4)=N'PROC' BEGIN SET @f386=@p386; BREAK; END;
        SET @p386+=6;
    END;
    IF @f386>0 SET @L386=STUFF(@L386,@f386,6,N'ALTER');
    EXEC sys.sp_executesql @L386;
END;
GO

/* ---------- Quyền cơ bản ---------- */
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ProductionOutput_PackagePlan TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ProductionOutput_PackageBuild TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ProductionOutput_VoucherCartons TO MES_Operator;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='386')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('386',N'Production output PackagePlan/PackageBuild v3 (no FVN-PALLET), VoucherCartons 850, remove ComponentLotLabelHistory from LabelPrint_Request');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='386';
GO
