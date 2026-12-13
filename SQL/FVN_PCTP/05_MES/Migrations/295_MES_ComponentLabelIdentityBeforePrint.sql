/*
 Migration 295: register component carton QR as a Handling Unit before its first label print.
 Depends on 293, 294, 222 and 224. SQL Server 2016 compatible.
 Does not post inventory and does not create HU content. The existing QR is preserved verbatim.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 59500,N'Migration 295 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
    THROW 59501,N'Cần migration 293.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
    THROW 59502,N'Cần migration 294.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='224')
    THROW 59503,N'Cần migration 224.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='222')
    THROW 59504,N'Cần migration 222.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063')
    THROW 59507,N'Cần migration 063 để giữ nguyên cơ chế tem pallet hiện hữu.',1;
IF OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLotLabelHistory',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLabelClaim',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentPalletLabelHistory',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve',N'P') IS NULL
    THROW 59505,N'Thiếu bảng nền cho đăng ký tem linh kiện.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295')
    THROW 59506,N'Migration 295 đã được ghi nhận; không chạy lại.',1;
GO

/* Idempotently ensure the existing component QR has a HU identity before printing.
   For an FG QR, the HU must already exist. This procedure never creates an FG HU. */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_EnsureLabelIdentity AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_EnsureLabelIdentity
    @QrPayload nvarchar(120),
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @QrPayload IS NULL OR @ActorCode IS NULL
        THROW 59510,N'QR và người thao tác là bắt buộc.',1;

    DECLARE @HuId bigint,@Site nvarchar(30),@LotId bigint,@LotNo nvarchar(120),@TemNo int,
            @LotSite nvarchar(30),@LotStatus varchar(20),@Code nvarchar(80),@Lock int;
    SELECT @LotId=c.ComponentLotId,@LotNo=c.LotNo,@TemNo=c.TemNo,
           @LotSite=c.SiteCode,@LotStatus=c.Status
      FROM MES.FVN_ComponentLot c
     WHERE c.QrPayload=@QrPayload;

    IF @LotId IS NOT NULL AND @LotStatus='CANCELLED'
        THROW 59512,N'Tem LOT đã hủy, không được in hoặc in lại.',1;

    SELECT @HuId=HandlingUnitId,@Site=SiteCode
      FROM MES.FVN_HandlingUnit
     WHERE QrPayload=@QrPayload;

    IF @HuId IS NOT NULL
    BEGIN
        IF @LotId IS NOT NULL AND @Site<>@LotSite
            THROW 59515,N'QR đã ánh xạ sang HU ở Site khác với ComponentLot.',1;
        SELECT @HuId HandlingUnitId,@Site SiteCode,@QrPayload QrPayload;
        RETURN;
    END;

    IF @LotId IS NULL
        THROW 59511,N'QR chưa được đăng ký thành HU. Không tự tạo danh tính mới khi in tem.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        SET @Lock=0;
        EXEC @Lock=sys.sp_getapplock
             @Resource=N'FVN_HU_LabelIdentity:'+@QrPayload,
             @LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 59513,N'Không khóa được danh tính tem để đăng ký HU.',1;

        SELECT @HuId=HandlingUnitId,@Site=SiteCode
          FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK)
         WHERE QrPayload=@QrPayload;

        IF @HuId IS NULL
        BEGIN
            SET @Code=LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80);
            IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit
                      WHERE SiteCode=@LotSite AND ContainerCode=@Code AND QrPayload<>@QrPayload)
                THROW 59514,N'Mã ContainerCode đã thuộc QR khác; dừng để đối soát, không tự đổi QR.',1;

            INSERT MES.FVN_HandlingUnit
                (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
                 CreatedBy,SealedBy,SealedAtUtc)
            VALUES
                (@LotSite,@Code,@QrPayload,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
            SET @HuId=SCOPE_IDENTITY();
            SET @Site=@LotSite;

            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HuId)
            BEGIN
                INSERT MES.FVN_HandlingUnitLifecycle
                    (HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
                VALUES(@HuId,'AWAITING_RECEIPT',SYSUTCDATETIME(),@ActorCode);

                INSERT MES.FVN_HandlingUnitLifecycleEvent
                    (HandlingUnitId,EventType,FromState,ToState,SourceDocumentType,SourceDocumentId,
                     IdempotencyKey,ActorCode)
                VALUES(@HuId,'HU_CREATED',NULL,'AWAITING_RECEIPT',N'COMPONENT_PO_LOT',@LotId,
                       N'M295-COMP-HU-'+CONVERT(nvarchar(30),@HuId),@ActorCode);
            END;
        END
        ELSE IF @Site<>@LotSite
            THROW 59515,N'QR đã ánh xạ sang HU ở Site khác với ComponentLot.',1;

        COMMIT TRANSACTION;
        SELECT @HuId HandlingUnitId,@Site SiteCode,@QrPayload QrPayload;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* Migration 224 originally expected the HU content row to be created only at first receipt.
   Now the HU shell may already exist from label issuance; insert its content on first receipt,
   then accumulate later partial receipts. Inventory is still posted only by the receipt transaction. */
ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,
    @Quantity decimal(19,6),
    @Actor nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 59520,N'Helper phải chạy bên trong transaction nhập kho.',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@Actor)),N'') IS NULL
        THROW 59521,N'Thiếu ComponentLot, số lượng hoặc người thao tác.',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120);
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,
           @Qr=c.QrPayload,@MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo
      FROM MES.FVN_ComponentLot c
      LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
     WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 59522,N'Không tìm thấy ComponentLot.',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL
        THROW 59523,N'ComponentLot chưa liên kết MaterialLot chuẩn.',1;
    IF LEN(@Qr)>120 THROW 59524,N'QR tem vượt quá 120 ký tự.',1;

    DECLARE @Lock int,@Resource nvarchar(255)=N'FVN_TemHandlingUnit:'+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',
         @LockOwner='Transaction',@LockTimeout=15000;
    IF @Lock<0 THROW 59525,N'Không khóa được thùng tem linh kiện.',1;

    DECLARE @HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16);
    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
      FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;

    IF @HuId IS NULL
    BEGIN
        DECLARE @Code nvarchar(80)=LEFT(N'TEM-'+@LotNo+N'-'+CONVERT(nvarchar(10),@TemNo),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@Code,@Qr,'BOX','SEALED',@Actor,@Actor,SYSUTCDATETIME());
        SET @HuId=SCOPE_IDENTITY();
        SET @HuSite=@Site;
        SET @HuStatus='SEALED';
    END;
    IF @HuSite<>@Site OR @HuStatus<>'SEALED'
        THROW 59526,N'Thùng tem không thuộc Site hoặc không ở trạng thái SEALED.',1;

    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId)
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent
                      WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part)
            THROW 59527,N'Thùng đã chứa Part/LOT khác với ComponentLot.',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=PackedQty+@Quantity,AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
         WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
    END
    ELSE
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
END;
GO

/* New shared print history is the source for future component label prints.
   Keep old INITIAL_PRINT history as a read-only compatibility source during transition. */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData
    @PurchaseOrderId bigint,
    @OnlyUnprinted bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0
        THROW 59530,N'PurchaseOrderId không hợp lệ.',1;
    ;WITH x AS
    (
        SELECT c.ComponentLotId,c.LotNo,c.TemNo,c.QrPayload,c.PartNo,l.PartDescription,
               c.IssuedQty,c.LotIssueDate,l.[LineNo],
               ROW_NUMBER() OVER(PARTITION BY l.PurchaseOrderLineId ORDER BY c.ComponentLotId) AS Seq,
               h.PurchaseOrderNo,h.SiteCode,h.SupplierCode,h.SupplierNameSnapshot AS SupplierName,
               CASE WHEN EXISTS
               (
                   SELECT 1 FROM MES.FVN_ComponentLotLabelHistory old
                    WHERE old.ComponentLotId=c.ComponentLotId AND old.ActionCode='INITIAL_PRINT'
               ) OR EXISTS
               (
                   SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
                   JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId
                    WHERE hu.QrPayload=c.QrPayload AND p.PrintPurpose='ORIGINAL' AND p.PrintStatus IN('REQUESTED','PRINTED')
               ) THEN 1 ELSE 0 END AS IsPrinted,
               (SELECT MIN(z.PrintedAtUtc) FROM
                    (SELECT p.PrintedAtUtc
                       FROM MES.FVN_HandlingUnitLabelPrint p
                       JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId
                      WHERE hu.QrPayload=c.QrPayload AND p.PrintPurpose='ORIGINAL' AND p.PrintStatus='PRINTED'
                     UNION ALL
                     SELECT old.RequestedAtUtc
                       FROM MES.FVN_ComponentLotLabelHistory old
                      WHERE old.ComponentLotId=c.ComponentLotId AND old.ActionCode='INITIAL_PRINT') z
               ) AS FirstPrintedAtUtc,
               c.Status AS LotStatus
          FROM MES.FVN_ComponentLot c
          JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
          JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId=l.PurchaseOrderId
         WHERE l.PurchaseOrderId=@PurchaseOrderId
    )
    SELECT * FROM x
     WHERE LotStatus<>'CANCELLED' AND (@OnlyUnprinted=0 OR IsPrinted=0)
     ORDER BY [LineNo],ComponentLotId;
END;
GO

/* Harden shared print requests: serialize by HU, block duplicate ORIGINAL and unresolved REQUESTED jobs. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintRequest
    @QrPayload nvarchar(120),
    @PrintPurpose varchar(8),
    @ReprintReason varchar(20)=NULL,
    @PreviousLabelDisposition varchar(16)=NULL,
    @ReplacesLabelPrintId bigint=NULL,
    @LabelTemplateCode nvarchar(80),
    @LabelTemplateVersion nvarchar(40),
    @CopyCount int=1,
    @RequestedBy nvarchar(128),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    SET @RequestedBy=NULLIF(LTRIM(RTRIM(@RequestedBy)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @PrintPurpose=UPPER(LTRIM(RTRIM(ISNULL(@PrintPurpose,''))));
    SET @ReprintReason=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@ReprintReason,''))),''));
    SET @PreviousLabelDisposition=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@PreviousLabelDisposition,''))),''));

    IF @QrPayload IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
       OR @RequestedBy IS NULL OR @IdempotencyKey IS NULL OR @CopyCount IS NULL OR @CopyCount<=0
        THROW 59405,N'Thiếu QR, mẫu tem, phiên bản, người yêu cầu, khóa chống lặp hoặc số bản in không hợp lệ.',1;
    IF @PrintPurpose NOT IN('ORIGINAL','REPRINT')
        THROW 59406,N'PrintPurpose chỉ nhận ORIGINAL hoặc REPRINT.',1;
    IF @PrintPurpose='ORIGINAL' AND
       (@ReprintReason IS NOT NULL OR @PreviousLabelDisposition IS NOT NULL OR @ReplacesLabelPrintId IS NOT NULL)
        THROW 59407,N'Tem ORIGINAL không được khai báo lý do/thay thế tem cũ.',1;
    IF @PrintPurpose='REPRINT' AND
       (@ReprintReason NOT IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
        OR @PreviousLabelDisposition NOT IN('REMOVED','DESTROYED','LOST','NOT_PRESENT'))
        THROW 59408,N'Tem REPRINT bắt buộc có lý do và cách xử lý tem cũ.',1;

    DECLARE @HandlingUnitId bigint;
    SELECT @HandlingUnitId=h.HandlingUnitId
    FROM MES.FVN_HandlingUnit h
    WHERE h.QrPayload=@QrPayload;

    IF @HandlingUnitId IS NULL
        THROW 59409,N'QR không ánh xạ tới Handling Unit hiện có. Không được tạo HU mới trong thao tác in lại.',1;

    IF @ReplacesLabelPrintId IS NOT NULL AND NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.LabelPrintId=@ReplacesLabelPrintId
          AND p.HandlingUnitId=@HandlingUnitId
          AND p.QrPayloadSnapshot=@QrPayload
          AND p.PrintStatus='PRINTED'
    )
        THROW 59410,N'Tem được thay thế không phải tem đã in thành công của cùng HU/QR.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @ExistingId bigint;
        SELECT @ExistingId=LabelPrintId
        FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;

        IF @ExistingId IS NOT NULL
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                WHERE LabelPrintId=@ExistingId
                  AND HandlingUnitId=@HandlingUnitId
                  AND QrPayloadSnapshot=@QrPayload
                  AND PrintPurpose=@PrintPurpose
                  AND ISNULL(ReprintReason,'')=ISNULL(@ReprintReason,'')
                  AND ISNULL(PreviousLabelDisposition,'')=ISNULL(@PreviousLabelDisposition,'')
                  AND ISNULL(ReplacesLabelPrintId,0)=ISNULL(@ReplacesLabelPrintId,0)
                  AND LabelTemplateCode=@LabelTemplateCode
                  AND LabelTemplateVersion=@LabelTemplateVersion
                  AND CopyCount=@CopyCount
                  AND RequestedBy=@RequestedBy
            )
                THROW 59411,N'IdempotencyKey đã được dùng cho yêu cầu in khác.',1;

            COMMIT TRANSACTION;
            SELECT p.*,h.SiteCode,h.ContainerCode,h.HandlingUnitStatus
            FROM MES.FVN_HandlingUnitLabelPrint p
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
            WHERE p.LabelPrintId=@ExistingId;
            RETURN;
        END;

        /* Serialize every request for one HU. A pending request must be reconciled before another copy is sent. */
        SET @HandlingUnitId=NULL;
        SELECT @HandlingUnitId=HandlingUnitId
          FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK)
         WHERE QrPayload=@QrPayload;
        IF @HandlingUnitId IS NULL
            THROW 59550,N'QR không còn ánh xạ tới HU hiện có.',1;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
            WHERE HandlingUnitId=@HandlingUnitId AND PrintStatus='REQUESTED'
        )
            THROW 59551,N'HU đang có yêu cầu in chưa kết thúc. Cần đối soát trước khi in tiếp để tránh tem trùng.',1;
        IF @PrintPurpose='ORIGINAL' AND EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
            WHERE HandlingUnitId=@HandlingUnitId AND PrintPurpose='ORIGINAL' AND PrintStatus='PRINTED'
        )
            THROW 59552,N'HU đã có tem ORIGINAL in thành công. Hãy dùng quy trình REPRINT.',1;

        INSERT MES.FVN_HandlingUnitLabelPrint
        (
            HandlingUnitId,PrintPurpose,ReprintReason,PreviousLabelDisposition,
            ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
            CopyCount,PrintStatus,RequestedBy,IdempotencyKey
        )
        VALUES
        (
            @HandlingUnitId,@PrintPurpose,@ReprintReason,@PreviousLabelDisposition,
            @ReplacesLabelPrintId,@QrPayload,@LabelTemplateCode,@LabelTemplateVersion,
            @CopyCount,'REQUESTED',@RequestedBy,@IdempotencyKey
        );

        DECLARE @LabelPrintId bigint=SCOPE_IDENTITY();
        COMMIT TRANSACTION;

        SELECT p.*,h.SiteCode,h.ContainerCode,h.HandlingUnitStatus
        FROM MES.FVN_HandlingUnitLabelPrint p
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
        WHERE p.LabelPrintId=@LabelPrintId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* Prevent a stale client from claiming an ORIGINAL component label after the shared HU history has printed it. */
ALTER PROCEDURE MES.usp_FVN_ComponentLabel_Reserve
    @PurchaseOrderId bigint,
    @TargetKind varchar(10),
    @TargetIdsJson nvarchar(max),
    @ClaimedBy nvarchar(100),
    @TtlMinutes int=15
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 59540,N'PurchaseOrderId không hợp lệ.',1;
    IF @TargetKind NOT IN('LOT','PALLET') THROW 59541,N'TargetKind không hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@ClaimedBy)),N'') IS NULL THROW 59542,N'Thiếu người giữ chỗ.',1;
    IF @TtlMinutes IS NULL OR @TtlMinutes<1 OR @TtlMinutes>120 THROW 59543,N'TTL giữ chỗ không hợp lệ.',1;
    DECLARE @Ids TABLE(TargetId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint,[value]) FROM OPENJSON(@TargetIdsJson);
    IF NOT EXISTS(SELECT 1 FROM @Ids) THROW 59544,N'Không có tem cần giữ chỗ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
                      WHERE PurchaseOrderId=@PurchaseOrderId)
            THROW 59545,N'Không tìm thấy PO linh kiện.',1;
        DELETE MES.FVN_ComponentLabelClaim
         WHERE PurchaseOrderId=@PurchaseOrderId AND ExpiresAtUtc<=SYSUTCDATETIME();
        DECLARE @Token uniqueidentifier=NEWID(),@Now datetime2(3)=SYSUTCDATETIME();

        IF @TargetKind='LOT'
            INSERT MES.FVN_ComponentLabelClaim
                (TargetKind,TargetId,PurchaseOrderId,ClaimToken,ClaimedBy,ClaimedAtUtc,ExpiresAtUtc)
            SELECT 'LOT',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=i.TargetId AND c.Status<>'CANCELLED'
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                                                       AND l.PurchaseOrderId=@PurchaseOrderId
             WHERE NOT EXISTS
                   (SELECT 1 FROM MES.FVN_ComponentLotLabelHistory old
                     WHERE old.ComponentLotId=i.TargetId AND old.ActionCode='INITIAL_PRINT')
               AND NOT EXISTS
                   (SELECT 1 FROM MES.FVN_HandlingUnit hu
                     JOIN MES.FVN_HandlingUnitLabelPrint p ON p.HandlingUnitId=hu.HandlingUnitId
                    WHERE hu.QrPayload=c.QrPayload AND p.PrintPurpose='ORIGINAL' AND p.PrintStatus='PRINTED')
               AND NOT EXISTS
                   (SELECT 1 FROM MES.FVN_ComponentLabelClaim k
                     WHERE k.TargetKind='LOT' AND k.TargetId=i.TargetId);
        ELSE
            INSERT MES.FVN_ComponentLabelClaim
                (TargetKind,TargetId,PurchaseOrderId,ClaimToken,ClaimedBy,ClaimedAtUtc,ExpiresAtUtc)
            SELECT 'PALLET',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId=i.TargetId
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
                                                       AND l.PurchaseOrderId=@PurchaseOrderId
             WHERE NOT EXISTS
                   (SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory old
                     WHERE old.ComponentPalletId=i.TargetId AND old.ActionCode='INITIAL_PRINT')
               AND NOT EXISTS
                   (SELECT 1 FROM MES.FVN_ComponentLabelClaim k
                     WHERE k.TargetKind='PALLET' AND k.TargetId=i.TargetId);

        SELECT @Token ClaimToken,k.TargetId
          FROM MES.FVN_ComponentLabelClaim k WHERE k.ClaimToken=@Token ORDER BY k.TargetId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('295',N'Pre-register component label HU identity and unify component carton print audit');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295';
GO
