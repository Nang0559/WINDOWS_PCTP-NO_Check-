/*
 Migration 335A: lot increase A -> B (supplement record) + continued Pallet numbering.

 Business rules
   1. A finished-product LOT whose first output (run 1) is already distributed / received can be increased by a
      SUPPLEMENT record B. The original operation execution is never touched, so UQ_FVN_OperationExecution_LotStep
      stays in force. B keeps the same MaterialLot (same LotNo) as A.
   2. A supplement adds quantity only to (LOT + customer + receiving Location) pairs that already exist as a
      distribution line, and copies rule / customer / destination / pack spec from that base line.
   3. PalletNo continues per (LOT + customer + receiving Location) across all non-cancelled vouchers of that pair
      (A: 1..n, B: n+1..). CartonNo keeps restarting per pallet, HU QR / ContainerCode stay globally unique.
   4. A supplement is recorded AND handed over to the warehouse in one step (production authorises the increase),
      so the existing handover trigger (319) and the FG worklist (332) see it as a new pending voucher.
 Not covered here: cancelling a supplement. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59500,N'Migration 335A chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334')
    THROW 59501,N'Cần chạy migration 334 trước migration 335A.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='335A')
    THROW 59502,N'Migration 335A đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageBuild',N'P') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
    THROW 59503,N'Thiếu nền phân chia / package / sổ kho cần cho migration 335A.',1;
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'HandedOverAtUtc') IS NULL
    THROW 59504,N'Cần migration 319 (bàn giao ở mức phân chia) trước migration 335A.',1;
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NULL
    THROW 59505,N'Cần migration 257 (LabelMode) trước migration 335A.',1;
GO

/* 1. Supplement header. RunNo 1 is the original output; supplements start at 2. */
IF OBJECT_ID(N'MES.FVN_ProductionOutputSupplement',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ProductionOutputSupplement
    (
        SupplementId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ProductionOutputSupplement PRIMARY KEY,
        ProductionLotId bigint NOT NULL,
        MaterialLotId bigint NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        RunNo int NOT NULL,
        BaseOperationExecutionId bigint NOT NULL,
        SourceSlotId int NOT NULL,
        Qty decimal(19,6) NOT NULL,
        Reason nvarchar(500) NOT NULL,
        WipInventoryTransactionId bigint NULL,
        Status varchar(16) NOT NULL CONSTRAINT DF_FVN_OutputSupplement_Status DEFAULT('RECORDED'),
        PrintedAtUtc datetime2(3) NULL,
        PrintedBy nvarchar(100) NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputSupplement_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        CONSTRAINT UQ_FVN_OutputSupplement_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT UQ_FVN_OutputSupplement_LotRun UNIQUE(ProductionLotId,RunNo),
        CONSTRAINT FK_FVN_OutputSupplement_Lot FOREIGN KEY(ProductionLotId) REFERENCES MES.FVN_ProductionLot(ProductionLotId),
        CONSTRAINT FK_FVN_OutputSupplement_MaterialLot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
        CONSTRAINT FK_FVN_OutputSupplement_Execution FOREIGN KEY(BaseOperationExecutionId) REFERENCES MES.FVN_ProductionOperationExecution(OperationExecutionId),
        CONSTRAINT CK_FVN_OutputSupplement_Qty CHECK(Qty>0 AND Qty=ROUND(Qty,0) AND RunNo>=2),
        CONSTRAINT CK_FVN_OutputSupplement_Status CHECK(Status IN('RECORDED','CANCELLED'))
    );
END;
GO

/* 2. Distribution can be anchored by a supplement instead of an operation execution. */
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'SupplementId') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputDistribution ADD SupplementId bigint NULL;
GO
IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistribution')
          AND name=N'UQ_FVN_OutputDistribution_Execution')
    ALTER TABLE MES.FVN_ProductionOutputDistribution DROP CONSTRAINT UQ_FVN_OutputDistribution_Execution;
GO
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistribution')
          AND name=N'OperationExecutionId' AND is_nullable=0)
    ALTER TABLE MES.FVN_ProductionOutputDistribution ALTER COLUMN OperationExecutionId bigint NULL;
GO
/* A persisted computed key keeps "one distribution per execution" and "one per supplement" without a filtered index
   (no ANSI SET requirement for the existing writers). Supplement ids are negated so the two spaces never collide. */
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'AnchorKey') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputDistribution
        ADD AnchorKey AS (ISNULL(OperationExecutionId,-SupplementId)) PERSISTED;
GO
IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistribution')
              AND name=N'UQ_FVN_OutputDistribution_Anchor')
    ALTER TABLE MES.FVN_ProductionOutputDistribution ADD CONSTRAINT UQ_FVN_OutputDistribution_Anchor UNIQUE(AnchorKey);
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_OutputDistribution_Supplement')
    ALTER TABLE MES.FVN_ProductionOutputDistribution WITH CHECK
        ADD CONSTRAINT FK_FVN_OutputDistribution_Supplement FOREIGN KEY(SupplementId)
        REFERENCES MES.FVN_ProductionOutputSupplement(SupplementId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_OutputDistribution_Anchor')
    ALTER TABLE MES.FVN_ProductionOutputDistribution WITH CHECK
        ADD CONSTRAINT CK_FVN_OutputDistribution_Anchor
        CHECK((OperationExecutionId IS NOT NULL AND SupplementId IS NULL)
           OR (OperationExecutionId IS NULL AND SupplementId IS NOT NULL));
GO

/* 3. Voucher remembers which run (1 = original, 2.. = supplement) it belongs to. */
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'RunNo') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher
        ADD RunNo int NOT NULL CONSTRAINT DF_FVN_OutputPalletVoucher_RunNo DEFAULT(1);
GO

/* 4. Record a supplement: WIP receipt + distribution + lines + automatic handover, one transaction. */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputSupplement_Record',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutputSupplement_Record AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputSupplement_Record
    @ProductionLotId bigint,
    @LinesJson nvarchar(max),          -- [{"baseDistributionLineId":123,"qty":500}, ...]
    @Reason nvarchar(500),
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(170)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @ProductionLotId<=0 OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 59510,N'ProductionLotId, ActorCode và IdempotencyKey là bắt buộc.',1;
    IF @Reason IS NULL
        THROW 59511,N'Phải nhập lý do tăng LOT.',1;

    CREATE TABLE #In(BaseLineId bigint NOT NULL PRIMARY KEY, Qty decimal(19,6) NOT NULL);
    INSERT #In(BaseLineId,Qty)
    SELECT BaseLineId,SUM(Qty)
    FROM OPENJSON(@LinesJson) WITH(BaseLineId bigint '$.baseDistributionLineId', Qty decimal(19,6) '$.qty')
    GROUP BY BaseLineId;
    IF NOT EXISTS(SELECT 1 FROM #In)
        THROW 59512,N'Cần ít nhất một dòng bổ sung.',1;
    IF EXISTS(SELECT 1 FROM #In WHERE BaseLineId IS NULL OR BaseLineId<=0 OR Qty<=0 OR Qty<>ROUND(Qty,0))
        THROW 59513,N'Mỗi dòng bổ sung cần dòng phân chia gốc và số lượng nguyên dương.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @SupplementId bigint,@DistributionId bigint,@Site nvarchar(30),@Part nvarchar(100),
                @MaterialLotId bigint,@SourceSlotId int,@BaseExecId bigint,@RunNo int,@Qty decimal(19,6),
                @Txn bigint,@Ref nvarchar(80),@Now datetime2(3)=SYSUTCDATETIME();

        SELECT @SupplementId=SupplementId FROM MES.FVN_ProductionOutputSupplement WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;
        IF @SupplementId IS NOT NULL
        BEGIN
            COMMIT TRANSACTION;
            SELECT * FROM MES.FVN_ProductionOutputSupplement WHERE SupplementId=@SupplementId;
            RETURN;
        END;

        SELECT @Site=o.SiteCode,@Part=o.ProductPartNo,@MaterialLotId=l.MaterialLotId,
               @SourceSlotId=e.OutputSlotId,@BaseExecId=e.OperationExecutionId
        FROM MES.FVN_ProductionLot l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
        JOIN MES.FVN_ProductionOperationExecution e ON e.ProductionLotId=l.ProductionLotId
        JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId AND s.IsFinalOutput=1
        WHERE l.ProductionLotId=@ProductionLotId AND l.IsFinishedProduct=1;
        IF @Site IS NULL OR @SourceSlotId IS NULL
            THROW 59514,N'LOT chưa có lần hoàn thành công đoạn cuối, không thể ghi bổ sung.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation sm
                      JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
                      WHERE sm.SiteCode=@Site AND sm.SlotId=@SourceSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
                        AND a.IsActive=1 AND a.AreaCode='WIP')
            THROW 59515,N'Slot WIP nguồn của LOT không còn hoạt động.',1;

        /* Every base line must be a live line of THIS lot (original or an earlier supplement). */
        IF EXISTS(SELECT 1 FROM #In i
                  WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine l
                                   JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
                                   WHERE l.DistributionLineId=i.BaseLineId AND d.Status='RECORDED'
                                     AND d.MaterialLotId=@MaterialLotId AND d.SiteCode=@Site))
            THROW 59516,N'Dòng phân chia gốc không thuộc LOT này hoặc đã hủy.',1;

        SELECT @Qty=SUM(Qty) FROM #In;
        SELECT @RunNo=ISNULL(MAX(RunNo),1)+1 FROM MES.FVN_ProductionOutputSupplement WHERE ProductionLotId=@ProductionLotId;
        SET @Ref=CONVERT(nvarchar(60),@ProductionLotId)+N'-R'+CONVERT(nvarchar(10),@RunNo);

        EXEC dbo.usp_FVN_PCTP_PostStockMovement @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@MaterialLotId,
             @MovementType='PROD_RECEIPT',@Quantity=@Qty,@ReferenceType='OPERATION_WIP_OUTPUT',
             @IdempotencyKey=@IdempotencyKey,@ActorCode=@ActorCode,@InventoryTransactionId=@Txn OUTPUT,
             @ToSlotId=@SourceSlotId,@ToStockState='WIP',@ReferenceNo=@Ref,@ReferenceLineNo=@RunNo,@TransactionAtUtc=NULL;

        INSERT MES.FVN_ProductionOutputSupplement
            (ProductionLotId,MaterialLotId,SiteCode,PartNo,RunNo,BaseOperationExecutionId,SourceSlotId,Qty,Reason,
             WipInventoryTransactionId,Status,IdempotencyKey,CreatedBy)
        VALUES(@ProductionLotId,@MaterialLotId,@Site,@Part,@RunNo,@BaseExecId,@SourceSlotId,@Qty,@Reason,
             @Txn,'RECORDED',@IdempotencyKey,@ActorCode);
        SET @SupplementId=SCOPE_IDENTITY();

        INSERT MES.FVN_ProductionOutputDistribution
            (OperationExecutionId,SupplementId,ProductionLotId,SiteCode,PartNo,MaterialLotId,SourceSlotId,
             GoodQty,AllocatedQty,WipRemainderQty,Status,IdempotencyKey,CreatedBy,HandedOverAtUtc,HandedOverBy)
        VALUES(NULL,@SupplementId,@ProductionLotId,@Site,@Part,@MaterialLotId,@SourceSlotId,
             @Qty,@Qty,0,'RECORDED',@IdempotencyKey+N'-D',@ActorCode,@Now,@ActorCode);
        SET @DistributionId=SCOPE_IDENTITY();

        INSERT MES.FVN_ProductionOutputDistributionLine
            (DistributionId,[LineNo],CustomerNo,CatalogNo,CustomerPartNo,DestinationRuleId,DestinationSlotId,
             Qty,QtyPerCarton,QtyPerPallet,LabelMode)
        SELECT @DistributionId,ROW_NUMBER() OVER(ORDER BY i.BaseLineId),b.CustomerNo,b.CatalogNo,b.CustomerPartNo,
               b.DestinationRuleId,b.DestinationSlotId,i.Qty,b.QtyPerCarton,b.QtyPerPallet,b.LabelMode
        FROM #In i JOIN MES.FVN_ProductionOutputDistributionLine b ON b.DistributionLineId=i.BaseLineId;

        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_ProductionOutputSupplement WHERE SupplementId=@SupplementId;
        SELECT * FROM MES.FVN_ProductionOutputDistributionLine WHERE DistributionId=@DistributionId ORDER BY [LineNo];
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* 5. Preview for the UI: base lines of the lot + where numbering will continue for each pair. */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputSupplement_Context',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutputSupplement_Context AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputSupplement_Context
    @ProductionLotId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT MIN(l.DistributionLineId) AS BaseDistributionLineId,
           ml.LotNo AS [LOT],d.PartNo AS [Mã SP],
           l.CustomerNo AS [Khách hàng],sm.LocationNo AS [Kho nhận],
           l.QtyPerCarton,l.QtyPerPallet,
           SUM(l.Qty) AS [SL đã ghi nhận],SUM(l.ReceivedQty) AS [SL đã nhập],
           ISNULL(MAX(p.MaxPalletNo),0) AS [Pallet cuối],
           ISNULL(MAX(p.MaxPalletNo),0)+1 AS [Pallet tiếp theo],
           MAX(ISNULL(v.RunNo,1)) AS [Lần gần nhất]
    FROM MES.FVN_ProductionOutputDistribution d
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=d.SiteCode AND sm.SlotId=l.DestinationSlotId
         AND sm.IsPrimary=1 AND sm.IsActive=1
    LEFT JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId AND v.PackageStatus<>'CANCELLED'
    OUTER APPLY (SELECT MAX(pp.PalletNo) AS MaxPalletNo FROM MES.FVN_ProductionOutputPallet pp WHERE pp.VoucherId=v.VoucherId) p
    WHERE d.ProductionLotId=@ProductionLotId AND d.Status='RECORDED'
    GROUP BY ml.LotNo,d.PartNo,l.CustomerNo,sm.LocationNo,l.QtyPerCarton,l.QtyPerPallet
    ORDER BY l.CustomerNo,sm.LocationNo;
END;
GO

/* 6. Mark a supplement's labels as printed (the original PackageState proc is keyed by execution). */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputSupplement_MarkPrinted',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutputSupplement_MarkPrinted AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputSupplement_MarkPrinted
    @SupplementId bigint,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRAN;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistribution d
              JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
              WHERE d.SupplementId=@SupplementId
                AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher v WHERE v.DistributionLineId=l.DistributionLineId))
        THROW 59520,N'Chưa tạo đủ phiếu/tem cho bản ghi bổ sung.',1;
    UPDATE v SET PackageStatus='PRINTED',PrintedAtUtc=SYSUTCDATETIME(),PrintedBy=@ActorCode
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
    WHERE d.SupplementId=@SupplementId AND v.PackageStatus<>'CANCELLED';
    UPDATE MES.FVN_ProductionOutputSupplement SET PrintedAtUtc=SYSUTCDATETIME(),PrintedBy=@ActorCode
    WHERE SupplementId=@SupplementId AND PrintedAtUtc IS NULL;
    COMMIT;
END;
GO

/* 7. PackageBuild (251) with continued Pallet numbering per LOT + customer + receiving Location, and RunNo. */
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
                @CartonNoOverall int,@PackageQty decimal(19,6),
                @RunNo int,@LocationNo nvarchar(100),@PalletOffset int,@PalletIdx int,
                @LockName nvarchar(255),@LockResult int;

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
               @RunNo=ISNULL(s.RunNo,1)
        FROM MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_ProductionOutputDistribution d WITH(UPDLOCK,HOLDLOCK)
          ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
        LEFT JOIN MES.FVN_ProductionOutputSupplement s ON s.SupplementId=d.SupplementId
        WHERE l.DistributionLineId=@DistributionLineId;

        IF @DistributionId IS NULL
            THROW 58304,N'Dòng phân chia không tồn tại hoặc đã hủy.',1;
        IF @Qty<=0 OR @QtyPerCarton<=0 OR @QtyPerPallet<=0 OR @LotNo IS NULL
            THROW 58305,N'Số lượng, pack spec hoặc MaterialLot chưa hợp lệ.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine
                  WHERE DistributionLineId=@DistributionLineId AND ReceivedQty>0)
            THROW 58306,N'Không thể tạo lại package sau khi đã có nhận kho.',1;

        SELECT @LocationNo=sm.LocationNo FROM dbo.FVN_SlotMesLocation sm
        WHERE sm.SiteCode=@Site AND sm.SlotId=@DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1;
        IF @LocationNo IS NULL
            THROW 59530,N'Slot đích chưa map Location nhận hàng; không thể đánh số Pallet nối tiếp.',1;

        /* Serialise numbering per LOT + customer + receiving Location. */
        SET @LockName=N'PKGNO|'+@Site+N'|'+CONVERT(nvarchar(30),@MaterialLotId)+N'|'+ISNULL(@CustomerNo,N'')+N'|'+@LocationNo;
        EXEC @LockResult=sp_getapplock @Resource=@LockName,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @LockResult<0
            THROW 59531,N'Không khóa được dãy số Pallet của LOT; thử lại.',1;

        SET @VoucherNo=N'FG-'+@Site+N'-'+CONVERT(nvarchar(30),@DistributionId)+N'-'+CONVERT(nvarchar(12),@DistributionLineId);
        SET @VoucherQr=N'FVN-PALLET:'+CONVERT(nvarchar(36),NEWID());
        INSERT MES.FVN_ProductionOutputPalletVoucher
            (DistributionLineId,VoucherNo,QrPayload,SiteCode,PartNo,MaterialLotId,CustomerNo,
             CatalogNo,CustomerPartNo,DestinationSlotId,PlannedQty,QtyPerCarton,QtyPerPallet,IdempotencyKey,CreatedBy,RunNo)
        VALUES
            (@DistributionLineId,@VoucherNo,@VoucherQr,@Site,@Part,@MaterialLotId,@CustomerNo,
             @CatalogNo,@CustomerPartNo,@DestinationSlotId,@Qty,@QtyPerCarton,@QtyPerPallet,@IdempotencyKey,@ActorCode,@RunNo);
        SET @VoucherId=SCOPE_IDENTITY();

        SELECT @PalletOffset=ISNULL(MAX(p.PalletNo),0)
        FROM MES.FVN_ProductionOutputPalletVoucher v2
        JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v2.VoucherId
        JOIN dbo.FVN_SlotMesLocation sm2 ON sm2.SiteCode=v2.SiteCode AND sm2.SlotId=v2.DestinationSlotId
             AND sm2.IsPrimary=1 AND sm2.IsActive=1
        WHERE v2.SiteCode=@Site AND v2.MaterialLotId=@MaterialLotId AND v2.VoucherId<>@VoucherId
          AND v2.PackageStatus<>'CANCELLED'
          AND ISNULL(v2.CustomerNo,N'')=ISNULL(@CustomerNo,N'')
          AND sm2.LocationNo=@LocationNo;

        SET @PalletCount=CONVERT(int,CEILING(@Qty/CONVERT(decimal(19,6),@QtyPerPallet)));
        SET @PalletIdx=1;
        SET @TotalRemaining=@Qty;
        SET @CartonNoOverall=0;

        WHILE @PalletIdx<=@PalletCount AND @TotalRemaining>0
        BEGIN
            SET @PalletNo=@PalletOffset+@PalletIdx;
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
                    @HandlingUnitId=@HuId OUTPUT,@QrPayload=@HuQr OUTPUT;
                EXEC MES.usp_FVN_HandlingUnit_AddLot
                    @HandlingUnitId=@HuId,@MaterialLotId=@MaterialLotId,@PackedQty=@CartonQty,@Actor=@ActorCode;
                EXEC MES.usp_FVN_HandlingUnit_Seal @HandlingUnitId=@HuId,@Actor=@ActorCode;

                INSERT MES.FVN_ProductionOutputCarton(PalletId,HandlingUnitId,CartonNo,PlannedQty)
                VALUES(@PalletId,@HuId,@CartonNo,@CartonQty);
                SET @CartonNoOverall=@CartonNoOverall+1;
                SET @PalletRemaining=@PalletRemaining-@CartonQty;
                SET @TotalRemaining=@TotalRemaining-@CartonQty;
                SET @CartonNo=@CartonNo+1;
            END;
            SET @PalletIdx=@PalletIdx+1;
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

/* 8. FG worklist (332) now exposes the run number so the warehouse sees "Lần 2" next to the same LOT. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_WarehouseWorklist
    @SiteCode nvarchar(30),
    @LocationNo nvarchar(100)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @LocationNo=NULLIF(LTRIM(RTRIM(@LocationNo)),N'');
    IF @SiteCode=N'' THROW 59203,N'SiteCode là bắt buộc.',1;

    SELECT v.VoucherId,
           v.VoucherNo AS [Phiếu],
           v.QrPayload AS VoucherQrPayload,
           ml.LotNo AS [LOT],
           v.RunNo AS [Lần],
           v.PartNo AS [Mã SP],
           v.CustomerNo AS [Khách hàng],
           sm.LocationNo AS [Kho nhận],
           v.DestinationSlotId,
           v.PlannedQty AS [SL bàn giao],
           l.ReceivedQty AS [SL đã nhập],
           CAST(l.Qty-l.ReceivedQty AS decimal(19,6)) AS [SL còn thiếu],
           COUNT(DISTINCT p.PalletId) AS [Số Pallet],
           COUNT(DISTINCT c.CartonId) AS [Số Carton],
           SUM(c.PlannedQty) AS [SL đóng gói],
           MAX(v.HandedOverAtUtc) AS [Thời điểm bàn giao],
           CAST(1 AS bit) AS [Đã bàn giao]
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l
      ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d
      ON d.DistributionId=l.DistributionId AND d.Status='RECORDED'
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=v.SiteCode AND ml.PartNo=v.PartNo AND ml.MaterialLotId=v.MaterialLotId
    JOIN dbo.FVN_SlotMesLocation sm
      ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId
     AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a
      ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
     AND a.IsActive=1 AND a.AreaCode='FG'
    LEFT JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    LEFT JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
    WHERE v.SiteCode=@SiteCode
      AND v.PackageStatus IN('READY_TO_PRINT','PRINTED')
      AND v.HandedOverAtUtc IS NOT NULL
      AND l.Qty>l.ReceivedQty
      AND (@LocationNo IS NULL OR sm.LocationNo=@LocationNo)
    GROUP BY v.VoucherId,v.VoucherNo,v.QrPayload,ml.LotNo,v.RunNo,v.PartNo,v.CustomerNo,
             sm.LocationNo,v.DestinationSlotId,v.PlannedQty,l.Qty,l.ReceivedQty
    ORDER BY MAX(v.HandedOverAtUtc),v.VoucherNo;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='335A')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('335A',N'Production output LOT supplement (A to B) and continued Pallet numbering');
GO
