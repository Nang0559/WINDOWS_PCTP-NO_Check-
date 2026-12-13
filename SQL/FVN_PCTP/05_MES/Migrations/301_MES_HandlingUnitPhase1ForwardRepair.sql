/*
  Migration 301 - forward repair for the partially-applied 299/300 HU closure.
  SQL Server 2016 compatible. Never reruns migrations 299/300.
  Does not update inventory, receipt history, HU identity/QR, lifecycle state, or cutover state.
  Existing LEGACY_UNCLASSIFIED HUs are deliberately untouched.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60100,N'Migration 301 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    THROW 60101,N'Cần ledger migration 300 trước khi forward-repair.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='301')
    THROW 60102,N'Migration 301 đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60103,N'Thiếu Phase1Control; trạng thái DB không khớp precondition migration 301.',1;
IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1)<>1
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus<>'PREPARING')
    THROW 60104,N'Phase 1 không ở PREPARING; migration 301 không được phép sửa trạng thái cutover.',1;
IF OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleTransition',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P') IS NULL
    THROW 60105,N'Thiếu API/bảng nền bắt buộc; dừng trước khi thay đổi.',1;
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_CommandGuard',N'TR') IS NULL
    THROW 60106,N'Thiếu trigger command guard đã được migration 300 tạo; cần đối soát thủ công.',1;
IF NOT EXISTS(SELECT 1 FROM sys.parameters
              WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') AND name=N'@AllowPartial')
    THROW 60113,N'Delivery_Preflight không có @AllowPartial; cần sửa hợp đồng Preflight trước khi forward-repair.',1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD ReceivedHandlingUnitId bigint NULL;
    IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD ReceivedLabelPrintId bigint NULL;

    IF OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation
        (
            AllocationId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentReceiptHandlingUnitAllocation PRIMARY KEY,
            ComponentReceiptLineId bigint NOT NULL,
            ComponentLotId bigint NOT NULL,
            SourceHandlingUnitId bigint NOT NULL,
            ReceivedHandlingUnitId bigint NOT NULL,
            LabelPrintId bigint NULL,
            ReceivedQty decimal(19,6) NOT NULL,
            RemainingBeforeQty decimal(19,6) NOT NULL,
            RemainingAfterQty decimal(19,6) NOT NULL,
            SplitMode varchar(12) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ComponentReceiptHUAllocation_CreatedAt DEFAULT SYSUTCDATETIME(),
            CreatedBy nvarchar(128) NOT NULL,
            CONSTRAINT UQ_FVN_ComponentReceiptHUAllocation_Line UNIQUE(ComponentReceiptLineId),
            CONSTRAINT CK_FVN_ComponentReceiptHUAllocation_Mode CHECK(SplitMode IN('FULL','PARTIAL','FINAL')),
            CONSTRAINT CK_FVN_ComponentReceiptHUAllocation_Qty CHECK(ReceivedQty>0 AND RemainingBeforeQty>=ReceivedQty AND RemainingAfterQty>=0)
        );
    END;

    IF COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ComponentReceiptLineId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ComponentLotId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SourceHandlingUnitId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ReceivedHandlingUnitId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'LabelPrintId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'ReceivedQty') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainingBeforeQty') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'RemainingAfterQty') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'SplitMode') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'AllocationId') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'CreatedAtUtc') IS NULL
       OR COL_LENGTH(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'CreatedBy') IS NULL
        THROW 60107,N'Bảng allocation đã tồn tại nhưng cấu trúc không đúng; không tự ý sửa bảng.',1;

    IF EXISTS
    (
        SELECT 1 FROM sys.columns
        WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine')
          AND name IN(N'ReceivedHandlingUnitId',N'ReceivedLabelPrintId')
          AND (TYPE_NAME(user_type_id)<>'bigint' OR is_nullable<>1)
    )
        THROW 60112,N'Receipt HU/LabelPrint columns exist but have incompatible type/nullability.',1;

    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'FK_FVN_ComponentReceiptLine_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'FK_FVN_ComponentReceiptLine_ReceivedLabelPrint')
        ALTER TABLE MES.FVN_ComponentReceiptLine ADD CONSTRAINT FK_FVN_ComponentReceiptLine_ReceivedLabelPrint
            FOREIGN KEY(ReceivedLabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_Line')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Line
            FOREIGN KEY(ComponentReceiptLineId) REFERENCES MES.FVN_ComponentReceiptLine(ComponentReceiptLineId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_SourceHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_SourceHU
            FOREIGN KEY(SourceHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_ReceivedHU')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_ReceivedHU
            FOREIGN KEY(ReceivedHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId);
    IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation') AND name=N'FK_FVN_ComponentReceiptHUAllocation_Print')
        ALTER TABLE MES.FVN_ComponentReceiptHandlingUnitAllocation ADD CONSTRAINT FK_FVN_ComponentReceiptHUAllocation_Print
            FOREIGN KEY(LabelPrintId) REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId);

    IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentReceiptLine') AND name=N'UX_FVN_ComponentReceiptLine_ReceivedHU')
        CREATE UNIQUE INDEX UX_FVN_ComponentReceiptLine_ReceivedHU
            ON MES.FVN_ComponentReceiptLine(ReceivedHandlingUnitId)
            WHERE ReceivedHandlingUnitId IS NOT NULL;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                  WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK')
        INSERT MES.FVN_HandlingUnitLifecycleTransition(FromState,ToState,EventType)
        VALUES('IN_STOCK','IN_STOCK','RECEIVED_INTO_STOCK');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Existing API is altered in-place; no receipt/inventory data is posted by this DDL. */
ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(128),
    @ReceiptLineId bigint,@LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60053,N'Helper phải chạy trong transaction nhận linh kiện.',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ReceiptLineId IS NULL
       OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 60054,N'ComponentLot, số lượng, ReceiptLineId và Actor là bắt buộc.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE ComponentReceiptLineId=@ReceiptLineId AND ReceivedHandlingUnitId IS NOT NULL)
        THROW 60069,N'Dòng receipt đã được phân bổ HU; không được chạy helper lần hai.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @IssuedQty decimal(19,6),@TotalReceivedQty decimal(19,6),
            @RemainingBefore decimal(19,6),@RemainingAfter decimal(19,6),
            @SourceHuId bigint,@SourceSite nvarchar(30),@SourceStatus varchar(16),
            @SourceQty decimal(19,6),@SourceLife varchar(24),
            @ReceivedHuId bigint,@ReceivedQr nvarchar(120),@NewUid uniqueidentifier,
            @NewCode nvarchar(80),
            @PrintKey nvarchar(180),@PrintId bigint,@SplitMode varchar(12),@Lock int;

    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@Qr=c.QrPayload,
           @MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @IssuedQty=c.IssuedQty,@TotalReceivedQty=c.ReceivedQty
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 60055,N'Không tìm thấy component tem.',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL
        THROW 60056,N'Component tem chưa liên kết đầy đủ MaterialLot/PartNo.',1;
    IF NULLIF(LTRIM(RTRIM(@Qr)),N'') IS NULL OR LEN(@Qr)>120
        THROW 60057,N'QR tem rỗng hoặc vượt giới hạn 120 ký tự của HU.',1;
    IF @TotalReceivedQty<@Quantity OR @IssuedQty<@TotalReceivedQty
        THROW 60058,N'Số lượng receipt/component lot không hợp lệ.',1;

    SET @RemainingBefore=@IssuedQty-(@TotalReceivedQty-@Quantity);
    SET @RemainingAfter=@IssuedQty-@TotalReceivedQty;
    IF @RemainingBefore<=0 OR @RemainingAfter<0 OR @Quantity>@RemainingBefore
        THROW 60059,N'Số lượng nhận vượt phần còn lại của component LOT.',1;

    DECLARE @Resource nvarchar(255)=N'FVN_TemHandlingUnit:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60060,N'Không khóa được component tem.',1;

    SELECT @SourceHuId=HandlingUnitId,@SourceSite=SiteCode,@SourceStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;

    IF @SourceHuId IS NULL
    BEGIN
        SET @NewCode=LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@NewCode,@Qr,'BOX',CASE WHEN @RemainingAfter>0 THEN 'OPEN' ELSE 'SEALED' END,
               @Actor,CASE WHEN @RemainingAfter>0 THEN NULL ELSE @Actor END,
               CASE WHEN @RemainingAfter>0 THEN NULL ELSE SYSUTCDATETIME() END);
        SET @SourceHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@SourceHuId,@MaterialLotId,@Part,@InternalLot,NULL,
               CASE WHEN @RemainingAfter>0 THEN @RemainingAfter ELSE @Quantity END,@Actor);

        IF @RemainingAfter>0
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'AWAITING_RECEIPT','PRODUCTION_RELEASED',
                N'M300-CR-SOURCE-'+CONVERT(nvarchar(20),@ReceiptLineId),@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
        ELSE
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
                N'M300-CR-FULL-'+CONVERT(nvarchar(20),@ReceiptLineId),@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
    END
    ELSE
    BEGIN
        IF @SourceSite<>@Site OR @SourceStatus<>'OPEN'
            THROW 60061,N'HU QR nguồn đang nhận phải thuộc Site và ở trạng thái OPEN.',1;
        SELECT @SourceQty=c.PackedQty
        FROM MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK)
        WHERE c.HandlingUnitId=@SourceHuId AND c.MaterialLotId=@MaterialLotId AND c.PartNo=@Part;
        IF @SourceQty IS NULL OR @SourceQty<>@RemainingBefore
            THROW 60062,N'Số lượng HU QR nguồn không khớp số lượng chưa nhận trước giao dịch.',1;
        SET @SourceLife=NULL;
        SELECT @SourceLife=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@SourceHuId;
        IF @SourceLife<>'AWAITING_RECEIPT'
            THROW 60063,N'HU QR nguồn không ở AWAITING_RECEIPT; cần đối soát trước khi nhận tiếp.',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=CASE WHEN @RemainingAfter>0 THEN @RemainingAfter ELSE @Quantity END,
               AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@SourceHuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
        IF @@ROWCOUNT<>1 THROW 60064,N'Không cập nhật được số lượng còn lại trên HU nguồn.',1;
        IF @RemainingAfter=0
            EXEC MES.usp_FVN_HandlingUnit_Transition @SourceHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
                N'M300-CR-FINAL-'+CONVERT(nvarchar(20),@ReceiptLineId),@Actor,
                NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;
    END;

    IF @RemainingAfter>0
    BEGIN
        IF NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'') IS NULL
           OR NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'') IS NULL
            THROW 60065,N'Nhận một phần cần LabelTemplateCode/Version để phát hành và in QR HU riêng.',1;

        SET @NewUid=NEWID();
        SET @ReceivedQr=N'FVN-HU:'+CONVERT(nvarchar(36),@NewUid);
        SET @NewCode=N'HU-'+REPLACE(CONVERT(nvarchar(36),@NewUid),N'-',N'');
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@NewUid,@Site,@NewCode,@ReceivedQr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
        SET @ReceivedHuId=CONVERT(bigint,SCOPE_IDENTITY());

        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@ReceivedHuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
        EXEC MES.usp_FVN_HandlingUnit_Transition @ReceivedHuId,'IN_STOCK','RECEIVED_INTO_STOCK',
            N'M300-CR-OUTPUT-'+CONVERT(nvarchar(20),@ReceiptLineId),@Actor,
            NULL,NULL,N'COMPONENT_RECEIPT',@ReceiptLineId,0;

        SET @PrintKey=N'M300-CR-PRINT-'+CONVERT(nvarchar(20),@ReceiptLineId);
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest
            @QrPayload=@ReceivedQr,@PrintPurpose='ORIGINAL',@ReprintReason=NULL,
            @PreviousLabelDisposition=NULL,@ReplacesLabelPrintId=NULL,
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @CopyCount=1,@RequestedBy=@Actor,@IdempotencyKey=@PrintKey;
        SELECT @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey=@PrintKey;
        IF @PrintId IS NULL THROW 60066,N'Không tạo được yêu cầu in tem cho HU nhận một phần.',1;
        SET @SplitMode='PARTIAL';
    END
    ELSE
    BEGIN
        SET @ReceivedHuId=@SourceHuId;
        SET @ReceivedQr=@Qr;
        SET @PrintId=NULL;
        SET @SplitMode=CASE WHEN @RemainingBefore=@Quantity THEN 'FULL' ELSE 'FINAL' END;
    END;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,LabelPrintId,
         ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy)
    VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@ReceivedHuId,@PrintId,
           @Quantity,@RemainingBefore,@RemainingAfter,@SplitMode,@Actor);

    UPDATE MES.FVN_ComponentReceiptLine
       SET ReceivedHandlingUnitId=@ReceivedHuId,ReceivedLabelPrintId=@PrintId
    WHERE ComponentReceiptLineId=@ReceiptLineId AND InventoryTransactionId IS NOT NULL;
    IF @@ROWCOUNT<>1 THROW 60067,N'Không gắn được HU nhận thực tế vào dòng receipt.',1;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit
    @ComponentLotId bigint,
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 60071,N'Legacy tem backfill phải chạy trong transaction riêng.',1;
    IF @ComponentLotId IS NULL OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 60072,N'ComponentLotId và Actor là bắt buộc.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @Qty decimal(19,6),@IssuedQty decimal(19,6),@HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),
            @ContentQty decimal(19,6),@ContentLot bigint,@ContentPart nvarchar(100),
            @ContentRows bigint,@HuLifecycle varchar(24),
            @LotReceivedTotal decimal(19,6),@LotOnHandTotal decimal(19,6),@Lock int;
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,
           @Qr=c.QrPayload,@MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @Qty=c.ReceivedQty,@IssuedQty=c.IssuedQty
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId AND c.Status IN('RECEIVED','PARTIALLY_RECEIVED');
    IF @Site IS NULL THROW 60073,N'Không tìm thấy component tem hợp lệ để backfill.',1;
    IF @Qty IS NULL OR @Qty<=0 OR @Qty>@IssuedQty OR @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL
        THROW 60074,N'Tem cũ thiếu LOT/Part/MaterialLot hoặc ReceivedQty hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@Qr)),N'') IS NULL OR LEN(@Qr)>120
        THROW 60075,N'QR tem cũ rỗng hoặc vượt giới hạn 120 ký tự.',1;

    /* The old tem-level flow cannot prove each tem's remaining PART/WIP quantity
       after any issue. Backfill only when the complete LOT is still physically
       intact and no issue history exists; mirror the diagnostic's conservative rule. */
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentIssueLine WHERE MaterialLotId=@MaterialLotId)
        THROW 60078,N'LOT đã có lịch sử xuất linh kiện; không thể suy ra tồn riêng từng tem để backfill.',1;

    SELECT @LotReceivedTotal=SUM(c.ReceivedQty)
    FROM MES.FVN_ComponentLot c
    WHERE c.MaterialLotId=@MaterialLotId AND c.Status<>'CANCELLED';

    SELECT @LotOnHandTotal=SUM(b.OnHandQty)
    FROM MES.FVN_InventoryBalance b
    WHERE b.SiteCode=@Site AND b.PartNo=@Part AND b.MaterialLotId=@MaterialLotId;

    IF ISNULL(@LotOnHandTotal,0)<ISNULL(@LotReceivedTotal,0)
        THROW 60079,N'Tồn LOT hiện tại thấp hơn tổng số lượng tem đã nhận; cần đối soát thủ công trước backfill.',1;

    DECLARE @Resource nvarchar(255)=N'FVN_LegacyTemBackfill:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 60076,N'Không khóa được QR tem cũ để backfill.',1;

    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;
    IF @HuId IS NOT NULL
    BEGIN
        SELECT @ContentRows=COUNT_BIG(*),
               @ContentQty=MAX(PackedQty),@ContentLot=MAX(MaterialLotId),@ContentPart=MAX(PartNo)
        FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HuId;

        SELECT @HuLifecycle=LifecycleState
        FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK)
        WHERE HandlingUnitId=@HuId;

        IF @HuSite<>@Site OR @HuStatus<>'SEALED' OR @ContentRows<>1
           OR @ContentLot<>@MaterialLotId OR @ContentPart<>@Part OR @ContentQty<>@Qty
           OR ISNULL(@HuLifecycle,'')<>'IN_STOCK'
            THROW 60077,N'QR tem đã gắn HU nhưng Site/physical status/content/lifecycle không khớp; cần đối soát thủ công.',1;
        RETURN;
    END;

    INSERT MES.FVN_HandlingUnit
        (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
    VALUES(@Site,LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80),
           @Qr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
    SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());

    INSERT MES.FVN_HandlingUnitContent
        (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
    VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Qty,@Actor);

    EXEC MES.usp_FVN_HandlingUnit_Transition
        @HandlingUnitId=@HuId,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
        @IdempotencyKey=N'M300-LEGACY-TEM-'+CONVERT(nvarchar(20),@ComponentLotId),
        @ActorCode=@Actor,@SourceDocumentType=N'LEGACY_COMPONENT_TEM',
        @SourceDocumentId=@ComponentLotId,@ReturnResult=0;
END;
GO

ALTER PROCEDURE MES.usp_FVN_Delivery_Confirm
    @DeliverySessionId uniqueidentifier,
    @ConfirmedBy nvarchar(128),
    @AllowPartial bit=1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR NULLIF(LTRIM(RTRIM(@ConfirmedBy)),N'') IS NULL
        THROW 58440,N'DeliverySessionId and confirmer are required.',1;

    DECLARE @Status varchar(20),@CanConfirm bit,
            @AllocationId bigint,@LineId bigint,@SiteCode nvarchar(30),
            @PartNo nvarchar(100),@LotId bigint,@LocationNo nvarchar(100),
            @StockState varchar(16),@Qty decimal(19,6),@TxnId bigint,
            @SessionReference nvarchar(100)=CONVERT(nvarchar(36),@DeliverySessionId),
            @IdempotencyKey nvarchar(180),@RowsPosted int=0;

    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status=SessionStatus
        FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId;
        IF @Status IS NULL THROW 58441,N'Delivery session was not found.',1;
        IF @Status='CONFIRMED'
        BEGIN
            COMMIT TRANSACTION;
            SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
                   COUNT(*) AS PostedAllocationCount
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED';
            SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
                   AllocatedQty,InventoryTransactionId,PostedAtUtc
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            ORDER BY DeliveryAllocationId;
            RETURN;
        END;

        EXEC MES.usp_FVN_Delivery_Preflight
            @DeliverySessionId=@DeliverySessionId,
            @CanConfirm=@CanConfirm OUTPUT,
            @EmitDetails=0,
            @AllowPartial=@AllowPartial;
        IF ISNULL(@CanConfirm,0)=0
            THROW 58442,N'Delivery preflight failed. Read preflight issues before confirming.',1;

        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=1;
        DECLARE AllocationCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DeliveryAllocationId,DeliverySessionLineId,SiteCode,PartNo,
                   MaterialLotId,LocationNo,StockState,AllocatedQty
            FROM MES.FVN_DeliveryAllocation WITH(UPDLOCK,HOLDLOCK)
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='ALLOCATED'
            ORDER BY DeliveryAllocationId;
        OPEN AllocationCursor;
        FETCH NEXT FROM AllocationCursor INTO
            @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;
        WHILE @@FETCH_STATUS=0
        BEGIN
            UPDATE MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
               SET ReservedQty=ReservedQty-@Qty,UpdatedAtUtc=SYSUTCDATETIME()
            WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId
              AND LocationNo=@LocationNo AND StockState=@StockState
              AND ReservedQty>=@Qty AND OnHandQty>=@Qty;
            IF @@ROWCOUNT<>1
                THROW 58443,N'Allocation reservation is missing or insufficient at confirmation.',1;

            SET @IdempotencyKey=N'DELIVERY:'+CONVERT(nvarchar(36),@DeliverySessionId)
                                +N':ALLOC:'+CONVERT(nvarchar(20),@AllocationId);
            SET @TxnId=NULL;
            EXEC dbo.usp_FVN_PCTP_PostStockMovementByLocation
                @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@LotId,
                @MovementType='ISSUE',@Quantity=@Qty,@ReferenceType='DELIVERY',
                @IdempotencyKey=@IdempotencyKey,@ActorCode=@ConfirmedBy,
                @InventoryTransactionId=@TxnId OUTPUT,@FromLocationNo=@LocationNo,
                @FromStockState=@StockState,@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL;
            IF @TxnId IS NULL
                THROW 58444,N'Canonical ISSUE did not return InventoryTransactionId.',1;

            UPDATE MES.FVN_DeliveryAllocation
               SET AllocationStatus='POSTED',InventoryTransactionId=@TxnId,PostedAtUtc=SYSUTCDATETIME()
            WHERE DeliveryAllocationId=@AllocationId AND DeliverySessionId=@DeliverySessionId
              AND AllocationStatus='ALLOCATED';
            IF @@ROWCOUNT<>1
                THROW 58445,N'Allocation status changed during confirmation.',1;
            SET @RowsPosted=@RowsPosted+1;
            FETCH NEXT FROM AllocationCursor INTO
                @AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;
        END;
        CLOSE AllocationCursor;
        DEALLOCATE AllocationCursor;

        /* All rows are now posted. A HU scan must be fully allocated before lifecycle becomes SHIPPED. */
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_DeliveryScan s
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId
            WHERE s.DeliverySessionId=@DeliverySessionId AND s.HandlingUnitId IS NOT NULL
              AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                         WHERE a.DeliveryScanId=s.DeliveryScanId)
              AND (s.ScanQty<>c.PackedQty
                   OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED'),0)<>c.PackedQty
                   OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                             WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='ALLOCATED')
                   OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                              WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='POSTED')
                       AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                  WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus='CANCELLED')))
        )
            THROW 60074,N'Xác nhận giao hàng chưa phân bổ đủ toàn bộ số lượng của HU.',1;
        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=0;

        UPDATE s
           SET ShippedQty=s.ShippedQty+x.PostedQty,
               LineStatus=CASE WHEN s.ShippedQty+x.PostedQty>=s.RequiredQty THEN 'SHIPPED' ELSE 'PARTIAL' END
        FROM MES.FVN_DeliverySessionLine s
        INNER JOIN
        (
            SELECT DeliverySessionLineId,SUM(AllocatedQty) AS PostedQty
            FROM MES.FVN_DeliveryAllocation
            WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
            GROUP BY DeliverySessionLineId
        ) x ON x.DeliverySessionLineId=s.DeliverySessionLineId
        WHERE s.DeliverySessionId=@DeliverySessionId;

        UPDATE MES.FVN_DeliveryScan
           SET ScanStatus='POSTED'
        WHERE DeliverySessionId=@DeliverySessionId AND ScanStatus='ALLOCATED'
          AND NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_DeliveryAllocation a
              WHERE a.DeliverySessionId=@DeliverySessionId
                AND a.DeliveryScanId=MES.FVN_DeliveryScan.DeliveryScanId
                AND a.AllocationStatus<>'POSTED'
          );
        UPDATE MES.FVN_DeliverySession
           SET SessionStatus='CONFIRMED',ClosedBy=@ConfirmedBy,ClosedAtUtc=SYSUTCDATETIME()
        WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='PREPARING';
        IF @@ROWCOUNT<>1
            THROW 58446,N'Delivery session state changed before final confirmation.',1;

        COMMIT TRANSACTION;
        SELECT @DeliverySessionId AS DeliverySessionId,'CONFIRMED' AS SessionStatus,
               @RowsPosted AS PostedAllocationCount;
        SELECT DeliveryAllocationId,DeliverySessionLineId,MaterialLotId,LocationNo,
               AllocatedQty,InventoryTransactionId,PostedAtUtc
        FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
        ORDER BY DeliveryAllocationId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_DELIVERY_CONFIRM',@value=0;
        IF CURSOR_STATUS('local','AllocationCursor')>=0 CLOSE AllocationCursor;
        IF CURSOR_STATUS('local','AllocationCursor')>-3 DEALLOCATE AllocationCursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Post
    @OperationId bigint,
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @ActorCode IS NULL
        THROW 59920,N'OperationId và ActorCode hợp lệ là bắt buộc.',1;

    DECLARE @started bit=0,@savepoint bit=0,@type varchar(12),@status varchar(12),@site nvarchar(30);
    BEGIN TRY
        IF @@TRANCOUNT=0
        BEGIN
            BEGIN TRANSACTION;
            SET @started=1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION HUOperationPostSave;
            SET @savepoint=1;
        END;

        SELECT @type=OperationType,@status=OperationStatus,@site=SiteCode
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE OperationId=@OperationId;
        IF @type IS NULL THROW 59921,N'Không tìm thấy chứng từ HU.',1;
        IF @status='POSTED'
        BEGIN
            IF @started=1 COMMIT TRANSACTION;
            SELECT OperationId,OperationType,OperationStatus,PostedBy,PostedAtUtc
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        IF @status<>'DRAFT' THROW 59922,N'Chỉ ghi sổ chứng từ DRAFT.',1;
        IF @type NOT IN('SPLIT','MERGE')
            THROW 59923,N'Chỉ SPLIT/MERGE được phép POST ở Giai đoạn 1; RECEIVE/ISSUE/SHIP/VOID/RECONCILE chưa được triển khai.',1;

        DECLARE @sourceCount int,@outputCount int;
        SELECT @sourceCount=COUNT(DISTINCT HandlingUnitId)
        FROM MES.FVN_HandlingUnitOperationLine
        WHERE OperationId=@OperationId AND LineRole='SOURCE';
        SELECT @outputCount=COUNT(DISTINCT HandlingUnitId)
        FROM MES.FVN_HandlingUnitOperationLine
        WHERE OperationId=@OperationId AND LineRole='OUTPUT';

        IF @type='SPLIT' AND (@sourceCount<>1 OR @outputCount<2)
            THROW 59924,N'SPLIT cần đúng 1 HU nguồn và ít nhất 2 HU đầu ra.',1;
        IF @type='MERGE' AND (@sourceCount<2 OR @outputCount<>1)
            THROW 59925,N'MERGE cần ít nhất 2 HU nguồn và đúng 1 HU đầu ra.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND (h.SiteCode<>@site OR l.PartNo IS NULL)
        )
            THROW 59926,N'Tất cả HU trong chứng từ phải thuộc cùng Site của chứng từ.',1;

        IF (SELECT COUNT(DISTINCT PartNo)
            FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId)<>1
            THROW 59931,N'SPLIT/MERGE chỉ được thực hiện giữa các HU cùng một PartNo.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            LEFT JOIN MES.FVN_HandlingUnitContent c
              ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId
              AND (c.HandlingUnitContentId IS NULL OR c.PartNo<>l.PartNo
                   OR c.PackedQty<>l.Quantity)
        )
            THROW 59927,N'Dòng chứng từ phải khớp chính xác PartNo, LOT và toàn bộ số lượng của HU; cần tách HU trước khi chia nhỏ.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine s
            JOIN MES.FVN_HandlingUnitOperationLine o
              ON o.OperationId=s.OperationId AND o.HandlingUnitId=s.HandlingUnitId
             AND o.LineRole='OUTPUT'
            WHERE s.OperationId=@OperationId AND s.LineRole='SOURCE'
        )
            THROW 59928,N'HU đầu ra phải có định danh mới, không được trùng HU nguồn.',1;

        IF EXISTS
        (
            SELECT 1
            FROM
            (
                SELECT OperationId,MaterialLotId,
                       SUM(CASE WHEN LineRole='SOURCE' THEN Quantity ELSE -Quantity END) AS DifferenceQty
                FROM MES.FVN_HandlingUnitOperationLine
                WHERE OperationId=@OperationId
                GROUP BY OperationId,MaterialLotId
            ) q
            WHERE q.DifferenceQty<>0
        )
            THROW 59929,N'Tổng số lượng nguồn và đầu ra phải cân bằng theo từng LOT.',1;

        /* Output QR must have a successful latest print before the source HU is retired. */
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            OUTER APPLY
            (
                SELECT TOP(1) p.PrintStatus
                FROM MES.FVN_HandlingUnitLabelPrint p
                WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=l.HandlingUnitId
                ORDER BY p.LabelPrintId DESC
            ) latest
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT'
              AND ISNULL(latest.PrintStatus,'')<>'PRINTED'
        )
            THROW 59954,N'Tất cả HU đầu ra phải có lượt in tem mới nhất PRINTED trước khi ghi sổ SPLIT/MERGE.',1;

        /* The command guard in migration 300 allows this transition only from this posting API. */
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=1;
        UPDATE MES.FVN_HandlingUnitOperation
           SET OperationStatus='POSTED',PostedBy=@ActorCode,PostedAtUtc=SYSUTCDATETIME()
        WHERE OperationId=@OperationId AND OperationStatus='DRAFT';
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=0;
        IF @@ROWCOUNT<>1 THROW 59930,N'Chứng từ đã được người khác ghi sổ hoặc thay đổi.',1;

        DECLARE @hu bigint,@role varchar(8),@key nvarchar(180),@to varchar(24),@event varchar(32);
        DECLARE hu_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT HandlingUnitId,LineRole
            FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId
            ORDER BY LineRole,HandlingUnitId;
        OPEN hu_cursor;
        FETCH NEXT FROM hu_cursor INTO @hu,@role;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @key=N'OP'+CONVERT(nvarchar(20),@OperationId)+N'-'+@role+N'-'+CONVERT(nvarchar(20),@hu);
            SET @to=CASE WHEN @role='SOURCE' THEN 'RETIRED' ELSE 'IN_STOCK' END;
            SET @event=CASE WHEN @role='SOURCE'
                            THEN CASE WHEN @type='SPLIT' THEN 'SPLIT_SOURCE_RETIRED' ELSE 'MERGE_SOURCE_RETIRED' END
                            ELSE CASE WHEN @type='SPLIT' THEN 'SPLIT_OUTPUT_CREATED' ELSE 'MERGE_OUTPUT_CREATED' END END;
            EXEC MES.usp_FVN_HandlingUnit_Transition
                @HandlingUnitId=@hu,@ToState=@to,@EventType=@event,
                @IdempotencyKey=@key,@ActorCode=@ActorCode,
                @OperationId=@OperationId,@OperationLineId=NULL,
                @SourceDocumentType=N'HU_OPERATION',@SourceDocumentId=@OperationId;
            FETCH NEXT FROM hu_cursor INTO @hu,@role;
        END;
        CLOSE hu_cursor;
        DEALLOCATE hu_cursor;

        IF @started=1 COMMIT TRANSACTION;
        SELECT OperationId,OperationType,OperationStatus,PostedBy,PostedAtUtc
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
        SELECT HandlingUnitId,LifecycleState,HandlingUnitStatus
        FROM MES.vw_FVN_HandlingUnitCurrent
        WHERE HandlingUnitId IN
        (
            SELECT HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId
        )
        ORDER BY HandlingUnitId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=0;
        IF CURSOR_STATUS('local','hu_cursor')>=0 CLOSE hu_cursor;
        IF CURSOR_STATUS('local','hu_cursor')>-3 DEALLOCATE hu_cursor;
        IF XACT_STATE()<>0
        BEGIN
            IF @started=1 ROLLBACK TRANSACTION;
            ELSE IF @savepoint=1 AND XACT_STATE()=1 ROLLBACK TRANSACTION HUOperationPostSave;
        END;
        THROW;
    END CATCH;
END;
GO

/* Create only the two missing receipt-HU guards; never drop or replace existing triggers. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
    EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle
ON MES.FVN_ComponentReceiptLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Posting bit=ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_COMPONENT_RECEIPT_POST'')),0);

    IF @Posting<>1 AND EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE i.InventoryTransactionId IS NOT NULL AND i.ReceivedHandlingUnitId IS NULL
    )
        THROW 60051,N''Receipt đã ghi sổ nhưng không gắn HU nhận thực tế; không được bỏ qua bước split/allocate HU.'',1;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        LEFT JOIN MES.FVN_ComponentReceiptHandlingUnitAllocation a
          ON a.ComponentReceiptLineId=i.ComponentReceiptLineId
        LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=i.ReceivedHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitContent c
          ON c.HandlingUnitId=i.ReceivedHandlingUnitId AND c.MaterialLotId=i.MaterialLotId AND c.PartNo=i.PartNo
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=i.ReceivedHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=i.ReceivedLabelPrintId
        WHERE i.ReceivedHandlingUnitId IS NOT NULL
          AND
          (
              a.ComponentReceiptLineId IS NULL
              OR h.HandlingUnitId IS NULL OR h.SiteCode<>i.SiteCode
              OR c.HandlingUnitContentId IS NULL OR c.PackedQty<>i.ReceivedQty
              OR ISNULL(l.LifecycleState,'''')<>''IN_STOCK''
              OR ISNULL(a.ReceivedHandlingUnitId,0)<>i.ReceivedHandlingUnitId
              OR ISNULL(a.LabelPrintId,0)<>ISNULL(i.ReceivedLabelPrintId,0)
              OR (a.SplitMode=''PARTIAL'' AND
                  (p.LabelPrintId IS NULL OR p.LabelSubjectType<>''HU'' OR p.LabelSubjectId<>i.ReceivedHandlingUnitId
                   OR p.PrintPurpose<>''ORIGINAL''))
          )
    )
        THROW 60052,N''Mapping receipt-HU không khớp audit, Site, LOT, số lượng, lifecycle hoặc yêu cầu in tem.'',1;
END;');
GO

IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly
    ON MES.FVN_ComponentReceiptHandlingUnitAllocation
    AFTER UPDATE,DELETE
    AS
    BEGIN
        SET NOCOUNT ON;
        THROW 60068,N''Lịch sử phân bổ receipt-HU là append-only; không được sửa/xóa.'',1;
    END;');
GO

/* Contract and structural validation before writing the 301 ledger row. */
IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'TR') IS NULL
    THROW 60108,N'Thiếu receipt-HU schema/trigger sau forward-repair.',1;

IF NOT EXISTS(SELECT 1 FROM sys.parameters
              WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P') AND name=N'@AllowPartial')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')) NOT LIKE N'%@AllowPartial=@AllowPartial%'
 OR NOT EXISTS(SELECT 1 FROM sys.parameters
               WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight',N'P') AND name=N'@AllowPartial')
    THROW 60109,N'Delivery_Confirm/Preflight chưa có hoặc chưa forward @AllowPartial.',1;

IF NOT EXISTS(SELECT 1 FROM sys.parameters
              WHERE object_id=OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') AND name=N'@ReceiptLineId')
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P')) NOT LIKE N'%INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation%'
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentReceipt_Post',N'P')) NOT LIKE N'%@ReceiptLineId=@ReceiptLineId%'
    THROW 60110,N'ComponentLot HU helper/receipt-post chưa khớp receipt-line allocation contract.',1;

IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) NOT LIKE N'%59954%'
 OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P')) NOT LIKE N'%FVN_HU_OPERATION_POST%'
    THROW 60111,N'Operation_Post chưa có output label gate hoặc command flag.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='301')
BEGIN
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('301',N'Forward repair for partially applied HU Phase 1 operational closure');
END;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('299','300','301')
ORDER BY MigrationVersion;
GO
