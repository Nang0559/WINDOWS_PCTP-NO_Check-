/* 384 - Chuẩn hóa cấu hình tem theo UNIFIED_LABEL_STANDARD.md / TEM_STANDARD.md / HANDLING_UNIT_LIFECYCLE.md
   và vá các lỗi rà soát từ migrations 296, 382, 383.
   KHÔNG sửa lại file 382/383 đã phát hành; mọi thay đổi đều nằm trong migration mới này (chạy lại được, SQL Server 2016 SP1 / compat >= 130).

   PHẦN A — Vá lỗi 296 / 382 / 383:
     1. MES.FVN_LotPlan.ResultLabelId: chuẩn hóa COLLATE Latin1_General_100_BIN2; usp_FVN_LotPlan_Link kiểm thêm Site/PartNo/trạng thái HU.
     2. MES.ufn_FVN_QrV3SingleLotMatches: từ chối khóa JSON thiếu (NULL) thay vì ISNULL(...,''); kiểm quantity đúng JSON number (OPENJSON type=2).
     3. MES.usp_FVN_HandlingUnit_ResolveQr (383) & MES.usp_FVN_LabelPrint_HistoryByQr (296): sửa HASHBYTES varbinary(1000) -> varbinary(1700)
        để khớp cột computed QrPayloadHash của 375 (QR v3 > 500 ký tự). HistoryByQr nới tham số lên nvarchar(850).
     4. MES.usp_FVN_Label_Resolve: siết kiểm UUID chữ thường hex [0-9a-f] giống CK_FVN_LabelIdentity_Format (374).
     5. MES.usp_FVN_ComponentPO_Release: dùng @own transaction để không rollback toàn bộ transaction cha khi gọi từ ComponentPO_Transition.
     6. MES.usp_FVN_ComponentLot_ReceiveHandlingUnit: chặn @IdempotencyKey > 162 ký tự ở nhánh nhận một phần (tránh cắt cụt hậu tố :REMAINDER)
        và bỏ comment nhắc tên thủ tục cũ (tránh cờ giả khi export).
     7. MES.usp_FVN_ComponentReceipt_Post: trim và gán lại @SiteCode/@ReceiptNo/@QrPayload/@ReceivedBy/@IdempotencyKey; đối chiếu ReceiptNo/TargetSlotId khi replay.
     8. MES.usp_FVN_ComponentPO_HuLifecycle: sửa JOIN nhánh RECEIPT_SPLIT để không mất lineage khi nhận một phần từ lần thứ 2 trở đi (cắt theo mốc, không phụ thuộc xuống dòng).
     9. MES.usp_FVN_ComponentLot_Void, ComponentPO_Transition (50/900), ComponentPoLine_ShortClose: chuyển HU AWAITING_RECEIPT liên quan sang VOID
        (trigger 299 tự đồng bộ HandlingUnitStatus='VOID'), không để lại tem sống mồ côi.

   PHẦN B — Chuẩn hóa cấu hình tem (additive, không phá luồng hiện hữu):
    10. MES.FVN_HandlingUnitContent.Uom nvarchar(20) NULL (bổ sung cho invariant LOT/Quantity/Uom của HANDLING_UNIT_LIFECYCLE §2).
    11. MES.FVN_HandlingUnit: thêm snapshot PackageSpecCode/PackageSpecVersion (nvarchar(40) NULL, bắt buộc đi cặp).
    12. MES.FVN_PackagingSpec (master có version, effective dates, AllowPartialCarton, AllowMultiLotCarton/Pallet, CartonsPerPallet, Uom)
        + usp_FVN_PackagingSpec_Upsert + usp_FVN_PackagingSpec_Resolve (song song FVN_ComponentPackSpec; chuyển dữ liệu ở migration 385).
    13. MES.FVN_HandlingUnitRelation (quan hệ PALLET-CARTON chuẩn, 1 carton tối đa 1 parent hiện tại, có lịch sử)
        + usp_FVN_HandlingUnit_Pack + usp_FVN_HandlingUnit_Unpack.
    14. Contract API §10.3-10.4: MES.usp_FVN_Label_ResolveV1 (4 result set: header, contents[], childLabelIds[], replacedByLabelIds[])
        + MES.usp_FVN_Label_History (timeline thống nhất: identity, lifecycle, print, relation).

   PHẦN C — Chuẩn hóa theo định nghĩa LIVE đã export tại 05_MES\Diagnostics\Result (cắt/thay theo mốc không phụ thuộc xuống dòng; lệch mốc = THROW):
    15. 3 trigger lifecycle (tr_FVN_DeliveryAllocation_HULifecycle, tr_FVN_HandlingUnitMaterialEvent_Lifecycle, tr_FVN_ProductionOutputReceipt_HULifecycle):
        gỡ nhánh sót OR h.QrPayload LIKE N'FVNFG|%' (do 351 + 382), đổi thông báo lỗi HU FVN-HU -> HU FVN.
    16. MES.usp_FVN_Delivery_CancelSession: gỡ khối gọi MES.usp_FVN_FgLotCombine_ReleaseSession (gỡ chặn purge 380).
    17. MES.usp_FVN_LabelPrint_Request: gỡ nhánh COMPONENT_LOT_COMBINE / FG_LOT_COMBINE / COMPONENT_PALLET (gỡ chặn purge 380).
        (Giữ PRODUCTION_ORDER_LABEL và kiểm FVN_ComponentLotLabelHistory cho tới khi C# hoàn tất cutover.)
    18. MES.usp_FVN_Delivery_ScanAndAllocate & MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit: bỏ tiền tố FVN-HU:/FVNFG| và chặn FVN_FgLotCombine,
        chuyển sang kiểm FVN| + ufn_FVN_QrV3Check(@QrPayload, h.LabelId)=1 (fail-closed theo UNIFIED_LABEL_STANDARD §4 & §13 #19).

   Chưa vá ở 384: MES.usp_FVN_ProductionOutput_PackageBuild (đang gọi chữ ký cũ usp_FVN_HandlingUnit_Create không có @LabelId; cần đổi chữ ký
   nhận danh sách LabelId/QR từ C# và bỏ FVN-PALLET:/FVN-PALLET-UNIT: — phải làm đồng bộ với C#).
   Sao lưu toàn bộ định nghĩa trước khi sửa vào MES.FVN_Backup384 (Rollback: Rollback/384_ROLLBACK.sql).
   CHƯA chạy thử trên SQL Server. Dải mã lỗi: 66900-66999. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66900,N'Migration 384 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('374','375','376','377','378','381','382','383'))<>8
    THROW 66901,N'Cần migrations 374, 375, 376, 377, 378, 381, 382 và 383 trước 384.',1;
IF (SELECT compatibility_level FROM sys.databases WHERE name=DB_NAME())<130
    THROW 66902,N'Cần compatibility level >= 130 (ISJSON/JSON_VALUE/OPENJSON).',1;
GO

/* ---------- Sao lưu định nghĩa gốc trước khi sửa (chỉ lưu lần đầu để rollback chuẩn xác) ---------- */
IF OBJECT_ID(N'MES.FVN_Backup384',N'U') IS NULL
    CREATE TABLE MES.FVN_Backup384
    (
        ObjectName nvarchar(300) NOT NULL CONSTRAINT PK_FVN_Backup384 PRIMARY KEY,
        ObjectKind nvarchar(12) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,
        SavedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Backup384_At DEFAULT SYSUTCDATETIME()
    );
GO
DECLARE @B384 TABLE(Name nvarchar(300),Kind nvarchar(12));
INSERT @B384 VALUES
    (N'MES.usp_FVN_LotPlan_Link',N'proc'),
    (N'MES.ufn_FVN_QrV3SingleLotMatches',N'function'),
    (N'MES.usp_FVN_HandlingUnit_ResolveQr',N'proc'),
    (N'MES.usp_FVN_LabelPrint_HistoryByQr',N'proc'),
    (N'MES.usp_FVN_Label_Resolve',N'proc'),
    (N'MES.usp_FVN_ComponentPO_Release',N'proc'),
    (N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'proc'),
    (N'MES.usp_FVN_ComponentReceipt_Post',N'proc'),
    (N'MES.usp_FVN_ComponentPO_HuLifecycle',N'proc'),
    (N'MES.usp_FVN_ComponentLot_Void',N'proc'),
    (N'MES.usp_FVN_ComponentPO_Transition',N'proc'),
    (N'MES.usp_FVN_ComponentPoLine_ShortClose',N'proc'),
    (N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'trigger'),
    (N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'trigger'),
    (N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'trigger'),
    (N'MES.usp_FVN_Delivery_CancelSession',N'proc'),
    (N'MES.usp_FVN_LabelPrint_Request',N'proc'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',N'proc'),
    (N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'proc');
INSERT MES.FVN_Backup384(ObjectName,ObjectKind,DefinitionBefore)
SELECT b.Name,b.Kind,OBJECT_DEFINITION(OBJECT_ID(b.Name))
FROM @B384 b
WHERE OBJECT_ID(b.Name) IS NOT NULL
  AND OBJECT_DEFINITION(OBJECT_ID(b.Name)) IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_Backup384 x WHERE x.ObjectName=b.Name);
GO

/* =====================================================================
   PHẦN A — VÁ LỖI TỪ MIGRATIONS 296 / 382 / 383
   ===================================================================== */

/* ---------- A1. LotPlan.ResultLabelId BIN2 + LotPlan_Link kiểm Site/PartNo/trạng thái HU ---------- */
IF EXISTS(SELECT 1 FROM sys.columns
          WHERE object_id=OBJECT_ID(N'MES.FVN_LotPlan') AND name=N'ResultLabelId'
            AND ISNULL(collation_name,N'')<>N'Latin1_General_100_BIN2')
BEGIN
    IF EXISTS(SELECT 1 FROM sys.indexes i JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
              JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
              WHERE i.object_id=OBJECT_ID(N'MES.FVN_LotPlan') AND c.name=N'ResultLabelId')
        THROW 66903,N'MES.FVN_LotPlan.ResultLabelId đang nằm trong index; xử lý index trước khi đổi collation BIN2.',1;
    ALTER TABLE MES.FVN_LotPlan ALTER COLUMN ResultLabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Link @LotPlanId bigint, @ResultQr nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Qr nvarchar(850)=LTRIM(RTRIM(ISNULL(@ResultQr,N'')));
    IF @LotPlanId IS NULL OR @LotPlanId<=0 OR @Qr=N'' THROW 65724,N'Cần LotPlanId và QR kết quả hợp lệ.',1;
    DECLARE @PlanSite nvarchar(30),@PlanPart nvarchar(100),@PlanStatus varchar(12);
    SELECT @PlanSite=SiteCode,@PlanPart=PartNo,@PlanStatus=PlanStatus FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
    IF @PlanSite IS NULL THROW 65715,N'Không tìm thấy kế hoạch.',1;
    IF @PlanStatus<>'COMPLETE' THROW 65722,N'Chỉ gắn kết quả cho kế hoạch đã COMPLETE.',1;

    DECLARE @HuId bigint,@Label varchar(36),@HuSite nvarchar(30),@HuLife varchar(24);
    SELECT @HuId=h.HandlingUnitId,@Label=h.LabelId,@HuSite=h.SiteCode,@HuLife=lc.LifecycleState
    FROM MES.FVN_HandlingUnit h
    LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    WHERE h.QrPayload=@Qr;
    IF @HuId IS NULL OR @Label IS NULL THROW 65724,N'QR kết quả không phải HU đã phát hành (cần LabelId).',1;
    IF @HuSite<>@PlanSite THROW 66904,N'HU kết quả thuộc Site khác kế hoạch.',1;
    IF ISNULL(@HuLife,'') IN('VOID','RETIRED','SHIPPED','CONSUMED') THROW 66905,N'HU kết quả đã ở trạng thái kết thúc (VOID/RETIRED/SHIPPED/CONSUMED).',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@HuId AND c.PartNo=@PlanPart)
        THROW 66906,N'HU kết quả không chứa đúng PartNo của kế hoạch.',1;

    UPDATE MES.FVN_LotPlan SET PlanStatus='LINKED',ResultQr=@Qr,ResultLabelId=@Label,ClosedAtUtc=SYSUTCDATETIME()
    WHERE LotPlanId=@LotPlanId AND PlanStatus='COMPLETE';
    IF @@ROWCOUNT<>1 THROW 65722,N'Chỉ gắn kết quả cho kế hoạch đã COMPLETE.',1;
    SELECT LotPlanId,PlanStatus,ResultQr,ResultLabelId FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
END;
GO

/* ---------- A2. ufn_FVN_QrV3SingleLotMatches: từ chối khóa JSON thiếu và quantity dạng chuỗi ---------- */
ALTER FUNCTION MES.ufn_FVN_QrV3SingleLotMatches
(@Qr nvarchar(850),@LabelId varchar(36),@Category varchar(10),@Type varchar(8),@Site nvarchar(30),@Part nvarchar(100),
 @Lot nvarchar(120),@Qty decimal(19,6),@Uom nvarchar(20))
RETURNS bit
AS
BEGIN
    /* 1 khi QR là FVN v3 mang đúng LabelId, đúng loại tem/Site/PartNo và có ĐÚNG MỘT dòng nội dung khớp LOT/số lượng(JSON number)/đơn vị.
       Thiếu bất kỳ khóa JSON bắt buộc nào (NULL) => 0. */
    IF @Qr IS NULL OR @LabelId IS NULL OR @Category IS NULL OR @Type IS NULL OR @Site IS NULL OR @Part IS NULL
       OR @Lot IS NULL OR @Qty IS NULL OR @Uom IS NULL RETURN 0;
    IF MES.ufn_FVN_QrV3Check(@Qr,@LabelId)=0 RETURN 0;
    DECLARE @J varchar(max)=MES.ufn_FVN_QrV3Json(@Qr);
    IF @J IS NULL RETURN 0;
    DECLARE @JCat varchar(40),@JType varchar(40),@JSite nvarchar(100),@JPart nvarchar(200);
    SELECT @JCat=JSON_VALUE(@J,'$.labelCategory'),@JType=JSON_VALUE(@J,'$.labelType'),
           @JSite=JSON_VALUE(@J,'$.site'),@JPart=JSON_VALUE(@J,'$.partNo');
    IF @JCat IS NULL OR @JType IS NULL OR @JSite IS NULL OR @JPart IS NULL RETURN 0;
    IF @JCat COLLATE Latin1_General_BIN2<>@Category COLLATE Latin1_General_BIN2
       OR @JType COLLATE Latin1_General_BIN2<>@Type COLLATE Latin1_General_BIN2 RETURN 0;
    IF @JSite COLLATE Latin1_General_BIN2<>@Site COLLATE Latin1_General_BIN2 RETURN 0;
    IF @JPart COLLATE Latin1_General_BIN2<>@Part COLLATE Latin1_General_BIN2 RETURN 0;
    IF (SELECT COUNT(*) FROM OPENJSON(@J,'$.contents'))<>1 RETURN 0;
    /* type=2 trong OPENJSON là JSON number (từ chối chuỗi số "100"). */
    IF NOT EXISTS(SELECT 1 FROM OPENJSON(@J,'$.contents[0]') WHERE [key]=N'quantity' AND [type]=2) RETURN 0;
    IF NOT EXISTS(SELECT 1 FROM OPENJSON(@J,'$.contents') WITH(lotNo nvarchar(120) '$.lotNo',quantity decimal(19,6) '$.quantity',uom nvarchar(20) '$.uom') x
                  WHERE x.lotNo IS NOT NULL AND x.uom IS NOT NULL AND x.quantity IS NOT NULL
                    AND x.lotNo COLLATE Latin1_General_BIN2=@Lot COLLATE Latin1_General_BIN2
                    AND x.quantity=@Qty
                    AND x.uom COLLATE Latin1_General_BIN2=@Uom COLLATE Latin1_General_BIN2) RETURN 0;
    RETURN 1;
END;
GO

/* ---------- A3. Sửa HASHBYTES varbinary(1000) -> varbinary(1700) ở ResolveQr & HistoryByQr ---------- */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr @QrPayload nvarchar(850),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @QrPayload IS NULL THROW 59760,N'QR là bắt buộc.',1;
    DECLARE @r TABLE(MatchKind varchar(24),SubjectType varchar(32),SubjectId bigint,HandlingUnitId bigint NULL,QrPayload nvarchar(850),
                     PartNo nvarchar(100) NULL,EffectiveQty decimal(19,6) NULL,LifecycleState varchar(24) NULL,HandlingUnitStatus varchar(16) NULL);
    INSERT @r SELECT 'HU','HU',v.HandlingUnitId,v.HandlingUnitId,v.QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
              FROM MES.vw_FVN_HandlingUnitCurrent v WHERE v.QrPayload=@QrPayload AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r) AND LEN(@QrPayload)<=120
        INSERT @r SELECT CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_VOUCHER' ELSE 'FG_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_OUTPUT_VOUCHER' ELSE 'FG_OUTPUT_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN vo.VoucherId ELSE p.PalletId END,
                         v.HandlingUnitId,@QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
                  FROM MES.FVN_ProductionOutputPalletVoucher vo
                  JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=vo.VoucherId
                  JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
                  JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=ct.HandlingUnitId
                  WHERE (vo.QrPayload=@QrPayload OR p.QrPayload=@QrPayload) AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r)
    BEGIN
        /* 375 tính QrPayloadHash trên varbinary(1700); varbinary(1000) cắt âm thầm QR v3 > 500 ký tự. */
        DECLARE @h binary(32)=CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1700),@QrPayload)));
        INSERT @r(MatchKind,SubjectType,SubjectId,HandlingUnitId,QrPayload)
        SELECT DISTINCT 'LABEL_SUBJECT',LabelSubjectType,LabelSubjectId,HandlingUnitId,@QrPayload
        FROM MES.FVN_HandlingUnitLabelPrint WHERE QrPayloadHash=@h AND QrPayloadSnapshot=@QrPayload;
    END;
    SELECT * FROM @r ORDER BY HandlingUnitId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_HistoryByQr',N'P') IS NOT NULL
    EXEC(N'ALTER PROCEDURE MES.usp_FVN_LabelPrint_HistoryByQr
        @QrPayload nvarchar(850)
    AS
    BEGIN
        SET NOCOUNT ON;
        SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'''');
        IF @QrPayload IS NULL THROW 59633,N''QR là bắt buộc.'',1;
        DECLARE @QrHash binary(32)=CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),@QrPayload)));
        SELECT * FROM MES.FVN_HandlingUnitLabelPrint
        WHERE QrPayloadHash=@QrHash AND QrPayloadSnapshot=@QrPayload
        ORDER BY RequestedAtUtc DESC,LabelPrintId DESC;
    END;');
GO

/* ---------- A4. Siết kiểm UUID hex chữ thường trong usp_FVN_Label_Resolve ---------- */
ALTER PROCEDURE MES.usp_FVN_Label_Resolve @LabelId varchar(36),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @LabelId IS NULL
       OR @LabelId COLLATE Latin1_General_100_BIN2 NOT LIKE '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]' COLLATE Latin1_General_100_BIN2
        THROW 66620,N'LabelId phải là UUID hex chữ thường 36 ký tự.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId) THROW 66621,N'LabelId chưa từng được cấp.',1;
    SELECT CONVERT(varchar(24),'HU') AS MatchKind,CONVERT(varchar(32),'HU') AS SubjectType,v.HandlingUnitId AS SubjectId,v.HandlingUnitId,
           v.QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus,h.LabelId
    FROM MES.FVN_HandlingUnit h JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=h.HandlingUnitId
    WHERE h.LabelId=@LabelId AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
END;
GO

/* ---------- A5. ComponentPO_Release dùng @own transaction ---------- */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_Release
    @PurchaseOrderId bigint, @ReleasedBy nvarchar(100), @LotIssueDate date = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 53210, 'PurchaseOrderId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ReleasedBy)), N'') IS NULL THROW 53211, 'ReleasedBy is required.', 1;
    DECLARE @own bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @own = 1 BEGIN TRANSACTION;
        DECLARE @Status varchar(20), @SupplierCode nvarchar(60), @SiteCode nvarchar(30);
        SELECT @Status = Status, @SupplierCode = SupplierCode, @SiteCode = SiteCode
          FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @PurchaseOrderId;
        IF @Status IS NULL THROW 53212, 'Component purchase order was not found.', 1;
        IF @Status IN ('CANCELLED', 'CLOSED') THROW 53213, 'Closed/cancelled order cannot be released.', 1;
        IF @Status IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED')
        BEGIN
            IF @own = 1 COMMIT TRANSACTION;
            SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
              FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
             WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
            RETURN;
        END;
        IF @Status <> 'VALIDATED' THROW 53214, 'Only a VALIDATED MES order can be released.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId AND (SiteCode <> @SiteCode OR OrderQty <= 0))
            THROW 53215, 'Order line SiteCode or quantity is invalid.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId)
            THROW 53216, 'Order has no lines.', 1;
        DECLARE @Missing nvarchar(2000), @MissingMsg nvarchar(2047);
        SET @Missing = (SELECT N', ' + x.PartNo
                          FROM (SELECT DISTINCT l.PartNo FROM MES.FVN_ComponentPurchaseOrderLine l
                                 WHERE l.PurchaseOrderId = @PurchaseOrderId
                                   AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPackSpec s
                                                    WHERE s.SiteCode = l.SiteCode AND s.PartNo = l.PartNo AND s.IsActive = 1
                                                      AND s.SupplierCode IN (@SupplierCode, N''))) x
                         ORDER BY x.PartNo FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(2000)');
        IF @Missing IS NOT NULL
        BEGIN
            SET @MissingMsg = N'Chưa có quy cách đóng gói cho mã: ' + STUFF(@Missing, 1, 2, N'') + N'. Khai báo quy cách rồi phát hành lại.';
            THROW 54360, @MissingMsg, 1;
        END;
        UPDATE MES.FVN_ComponentPurchaseOrder
           SET Status = 'RELEASED', ReleasedAtUtc = SYSUTCDATETIME(), ReleasedBy = @ReleasedBy,
               UpdatedAtUtc = SYSUTCDATETIME(), UpdatedBy = @ReleasedBy
         WHERE PurchaseOrderId = @PurchaseOrderId;
        IF @own = 1 COMMIT TRANSACTION;
        SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
          FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
         WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------- A6. ReceiveHandlingUnit: chặn IdempotencyKey > 162 ở nhánh nhận một phần ---------- */
/* 384: chỉ ALTER khi proc CHƯA mang bản vá 414/423 (kiểm theo định nghĩa hiện tại, trong chính batch này). */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P') IS NOT NULL AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')) IS NULL
    THROW 67160,N'Không đọc được định nghĩa proc nhận hàng; dừng để tránh ghi đè.',1;
IF CHARINDEX(N'RemainderTemNo',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N''))=0
   AND CHARINDEX(N'423_BEGIN',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_ReceiveHandlingUnit',N'P')),N''))=0
    EXEC sys.sp_executesql N'ALTER PROCEDURE MES.usp_FVN_ComponentLot_ReceiveHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(128),@ReceiptLineId bigint,@IdempotencyKey nvarchar(180),
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL,
    @ReceivedLabelId varchar(36)=NULL,@ReceivedQr nvarchar(850)=NULL,@RemainderLabelId varchar(36)=NULL,@RemainderQr nvarchar(850)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Actor=NULLIF(LTRIM(RTRIM(@Actor)),N'''');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''');
    IF @@TRANCOUNT=0 THROW 60053,N''Helper phải chạy trong transaction nhận linh kiện.'',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ReceiptLineId IS NULL OR @Actor IS NULL OR @IdempotencyKey IS NULL
        THROW 60054,N''ComponentLot, số lượng, ReceiptLineId, IdempotencyKey và Actor là bắt buộc.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE ComponentReceiptLineId=@ReceiptLineId AND ReceivedHandlingUnitId IS NOT NULL)
        THROW 60069,N''Dòng receipt đã được phân bổ HU; không được chạy helper lần hai.'',1;

    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,@MaterialLotId bigint,@InternalLot nvarchar(120),
            @IssuedQty decimal(19,6),@TotalReceivedQty decimal(19,6),@RemainingBefore decimal(19,6),@RemainingAfter decimal(19,6),
            @SourceHuId bigint,@SourceSite nvarchar(30),@SourceStatus varchar(16),@SourceQty decimal(19,6),@SourceLife varchar(24),
            @ReceivedHuId bigint,@RemainderHuId bigint,@NewUid uniqueidentifier,@NewCode nvarchar(80),@Uom nvarchar(20),@Qr nvarchar(850),
            @PrintId bigint,@PrintKey nvarchar(180),@SplitMode varchar(12),@Lock int,@TransitionKey nvarchar(180),@Res nvarchar(255),
            @ExpKey nvarchar(180);

    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo,
           @IssuedQty=c.IssuedQty,@TotalReceivedQty=c.ReceivedQty,@SourceHuId=c.HandlingUnitId,@Qr=c.QrPayload,
           @Uom=ISNULL(NULLIF(LTRIM(RTRIM(pl.UnitCode)),N''''),N''PCS'')
    FROM MES.FVN_ComponentLot c WITH(UPDLOCK,HOLDLOCK)
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    LEFT JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=c.PurchaseOrderLineId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 60055,N''Không tìm thấy component tem.'',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL OR @Part IS NULL THROW 60056,N''Component tem chưa liên kết đầy đủ MaterialLot/PartNo.'',1;
    IF @SourceHuId IS NULL THROW 66600,N''Tem chưa có HU (không phát hành qua usp_FVN_ComponentPO_IssueLabels).'',1;
    IF @TotalReceivedQty<@Quantity OR @IssuedQty<@TotalReceivedQty THROW 60058,N''Số lượng receipt/component lot không hợp lệ.'',1;
    SET @RemainingBefore=@IssuedQty-(@TotalReceivedQty-@Quantity);
    SET @RemainingAfter=@IssuedQty-@TotalReceivedQty;
    IF @RemainingBefore<=0 OR @RemainingAfter<0 OR @Quantity>@RemainingBefore THROW 60059,N''Số lượng nhận vượt phần còn lại của component LOT.'',1;

    SET @Res=CONCAT(N''FVN_TemHandlingUnit:'',CONVERT(nvarchar(20),@SourceHuId));
    EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
    IF @Lock<0 THROW 60060,N''Không khóa được component tem.'',1;

    SELECT @SourceSite=SiteCode,@SourceStatus=HandlingUnitStatus FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@SourceHuId;
    IF @SourceSite<>@Site OR @SourceStatus<>''OPEN'' THROW 60061,N''HU nguồn đang nhận phải thuộc Site và ở trạng thái OPEN.'',1;
    SELECT @SourceQty=c.PackedQty FROM MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK)
    WHERE c.HandlingUnitId=@SourceHuId AND c.MaterialLotId=@MaterialLotId AND c.PartNo=@Part;
    IF @SourceQty IS NULL OR @SourceQty<>@RemainingBefore THROW 60062,N''Số lượng HU nguồn không khớp số lượng chưa nhận trước giao dịch.'',1;
    SELECT @SourceLife=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@SourceHuId;
    IF @SourceLife<>''AWAITING_RECEIPT'' THROW 60063,N''HU nguồn không ở AWAITING_RECEIPT; cần đối soát trước khi nhận tiếp.'',1;

    IF @RemainingAfter=0
    BEGIN
        SELECT TOP(1) @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelSubjectType=''HU'' AND LabelSubjectId=@SourceHuId AND QrPayloadSnapshot=@Qr AND PrintStatus=''PRINTED''
        ORDER BY PrintedAtUtc DESC,LabelPrintId DESC;
        IF @PrintId IS NULL
            THROW 63131,N''Không tìm thấy bản in tem đã xác nhận PRINTED cho HU này. Không thể nhận bằng tem chưa phát hành.'',1;
        UPDATE MES.FVN_HandlingUnit SET HandlingUnitStatus=''SEALED'',SealedBy=@Actor,SealedAtUtc=SYSUTCDATETIME()
         WHERE HandlingUnitId=@SourceHuId AND HandlingUnitStatus=''OPEN'';
        IF @@ROWCOUNT<>1 THROW 60070,N''Không thể niêm phong HU nguồn khi nhận đủ.'',1;
        SET @TransitionKey=CONCAT(N''M383-CR-FULL-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@SourceHuId,@ToState=''IN_STOCK'',@EventType=''RECEIVED_INTO_STOCK'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        SET @ReceivedHuId=@SourceHuId;
        SET @SplitMode=CASE WHEN @RemainingBefore=@IssuedQty THEN ''FULL'' ELSE ''FINAL'' END;
    END
    ELSE
    BEGIN
        /* COMPREC: (8) + @IdempotencyKey + :REMAINDER (10) phải nằm trong nvarchar(180) của FVN_LabelIdentity. */
        IF LEN(@IdempotencyKey)>162
            THROW 66910,N''IdempotencyKey tối đa 162 ký tự cho nhận một phần (để tạo khóa COMPREC:<key>:RECEIVED/:REMAINDER <= 180).'',1;
        IF NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'''') IS NULL
            THROW 60065,N''Nhận một phần cần LabelTemplateCode/Version để phát hành và in tem HU riêng.'',1;
        IF @ReceivedLabelId IS NULL OR @ReceivedQr IS NULL OR @RemainderLabelId IS NULL OR @RemainderQr IS NULL OR @ReceivedLabelId=@RemainderLabelId
            THROW 66601,N''Nhận một phần cần 2 LabelId + 2 QR v3 khác nhau (phần đã nhận và phần còn lại) do C# dựng.'',1;
        SET @ExpKey=CONCAT(N''COMPREC:'',@IdempotencyKey,N'':RECEIVED'');
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@ReceivedLabelId AND IdempotencyKey=@ExpKey AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'')
            THROW 66602,N''LabelId phần đã nhận phải cấp với khóa COMPREC:<IdempotencyKey>:RECEIVED, cùng Site, COMPONENT/CARTON.'',1;
        SET @ExpKey=CONCAT(N''COMPREC:'',@IdempotencyKey,N'':REMAINDER'');
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@RemainderLabelId AND IdempotencyKey=@ExpKey AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'')
            THROW 66603,N''LabelId phần còn lại phải cấp với khóa COMPREC:<IdempotencyKey>:REMAINDER, cùng Site, COMPONENT/CARTON.'',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId IN(@ReceivedLabelId,@RemainderLabelId))
            THROW 66604,N''LabelId đã gắn HU khác.'',1;
        IF MES.ufn_FVN_QrV3SingleLotMatches(@ReceivedQr,@ReceivedLabelId,''COMPONENT'',''CARTON'',@Site,@Part,@InternalLot,@Quantity,@Uom)=0
            THROW 66605,N''QR phần đã nhận không khớp (LabelId/Site/PartNo/LOT/số lượng nhận/đơn vị).'',1;
        IF MES.ufn_FVN_QrV3SingleLotMatches(@RemainderQr,@RemainderLabelId,''COMPONENT'',''CARTON'',@Site,@Part,@InternalLot,@RemainingAfter,@Uom)=0
            THROW 66606,N''QR phần còn lại không khớp (LabelId/Site/PartNo/LOT/số lượng còn lại/đơn vị).'',1;

        SET @NewUid=NEWID(); SET @NewCode=CONCAT(N''HU-'',REPLACE(CONVERT(nvarchar(36),@NewUid),N''-'',N''''));
        INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@NewUid,@Site,@NewCode,@ReceivedQr,@ReceivedLabelId,''BOX'',''SEALED'',@Actor,@Actor,SYSUTCDATETIME());
        SET @ReceivedHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@ReceivedHuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
        SET @TransitionKey=CONCAT(N''M383-CR-OUTPUT-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@ReceivedHuId,@ToState=''IN_STOCK'',@EventType=''RECEIVED_INTO_STOCK'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        SET @PrintKey=CONCAT(N''M321-CR-PRINT-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest @QrPayload=@ReceivedQr,@PrintPurpose=''ORIGINAL'',@ReprintReason=NULL,
             @PreviousLabelDisposition=NULL,@ReplacesLabelPrintId=NULL,@LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
             @CopyCount=1,@RequestedBy=@Actor,@IdempotencyKey=@PrintKey;
        SELECT @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey=@PrintKey;
        IF @PrintId IS NULL THROW 60066,N''Không tạo được yêu cầu in tem cho HU nhận một phần.'',1;

        SET @TransitionKey=CONCAT(N''M383-REISSUE-VOID-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@SourceHuId,@ToState=''VOID'',@EventType=''VOIDED'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;

        SET @Res=CONCAT(N''FVN_ComponentLot:'',@Site,N'':'',@LotNo);
        EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
        IF @Lock<0 THROW 63801,N''Không khóa được LOT để đánh số tem mới.'',1;
        SET @NewUid=NEWID(); SET @NewCode=CONCAT(N''HU-'',REPLACE(CONVERT(nvarchar(36),@NewUid),N''-'',N''''));
        INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy)
        VALUES(@NewUid,@Site,@NewCode,@RemainderQr,@RemainderLabelId,''BOX'',''OPEN'',@Actor);
        SET @RemainderHuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@RemainderHuId,@MaterialLotId,@Part,@InternalLot,NULL,@RemainingAfter,@Actor);
        SET @TransitionKey=CONCAT(N''M383-CR-REMAINDER-'',CONVERT(nvarchar(20),@ReceiptLineId));
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@RemainderHuId,@ToState=''AWAITING_RECEIPT'',@EventType=''PRODUCTION_RELEASED'',
             @IdempotencyKey=@TransitionKey,@ActorCode=@Actor,@OperationId=NULL,@OperationLineId=NULL,
             @SourceDocumentType=N''COMPONENT_RECEIPT'',@SourceDocumentId=@ReceiptLineId,@ReturnResult=0;
        DECLARE @NewTemNo int;
        SELECT @NewTemNo=ISNULL(MAX(TemNo),0)+1 FROM MES.FVN_ComponentLot WHERE SiteCode=@Site AND LotNo=@LotNo;
        UPDATE MES.FVN_ComponentLot SET TemNo=@NewTemNo,QrPayload=@RemainderQr,LabelId=@RemainderLabelId,HandlingUnitId=@RemainderHuId
         WHERE ComponentLotId=@ComponentLotId;
        SET @SplitMode=''PARTIAL'';
    END;

    INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation
        (ComponentReceiptLineId,ComponentLotId,SourceHandlingUnitId,ReceivedHandlingUnitId,LabelPrintId,ReceivedQty,RemainingBeforeQty,RemainingAfterQty,SplitMode,CreatedBy,RemainderHandlingUnitId)
    VALUES(@ReceiptLineId,@ComponentLotId,@SourceHuId,@ReceivedHuId,@PrintId,@Quantity,@RemainingBefore,@RemainingAfter,@SplitMode,@Actor,@RemainderHuId);

    UPDATE MES.FVN_ComponentReceiptLine SET ReceivedHandlingUnitId=@ReceivedHuId,ReceivedLabelPrintId=@PrintId
     WHERE ComponentReceiptLineId=@ReceiptLineId AND InventoryTransactionId IS NOT NULL;
    IF @@ROWCOUNT<>1 THROW 60067,N''Không gắn được HU nhận thực tế vào dòng receipt.'',1;
END;';
ELSE
    PRINT N'384: giữ nguyên proc nhận hàng đã vá 414/423.';
GO

/* ---------- A7. ComponentReceipt_Post: trim & gán lại tham số + đối chiếu ReceiptNo/TargetSlotId khi replay ---------- */
ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post
    @SiteCode nvarchar(30),@ReceiptNo nvarchar(80),@QrPayload nvarchar(850),
    @Quantity decimal(19,6),@TargetSlotId int,@ReceivedBy nvarchar(100),
    @IdempotencyKey nvarchar(180),@ReceivedAtUtc datetime2(3)=NULL,
    @LabelTemplateCode nvarchar(80)=NULL,@LabelTemplateVersion nvarchar(40)=NULL,
    @ReceivedLabelId varchar(36)=NULL,@ReceivedQr nvarchar(850)=NULL,@RemainderLabelId varchar(36)=NULL,@RemainderQr nvarchar(850)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @ReceiptNo=NULLIF(LTRIM(RTRIM(@ReceiptNo)),N'');
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @ReceivedBy=NULLIF(LTRIM(RTRIM(@ReceivedBy)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @ReceivedQr=NULLIF(LTRIM(RTRIM(@ReceivedQr)),N'');
    SET @RemainderQr=NULLIF(LTRIM(RTRIM(@RemainderQr)),N'');
    IF @SiteCode IS NULL THROW 53220,'SiteCode is required.',1;
    IF @ReceiptNo IS NULL THROW 53221,'ReceiptNo is required.',1;
    IF @QrPayload IS NULL THROW 53222,'QR payload is required.',1;
    IF @Quantity IS NULL OR @Quantity<=0 THROW 53223,'Receive quantity must be positive.',1;
    IF @Quantity<>CONVERT(decimal(18,3),@Quantity) THROW 53234,'Receive quantity supports at most three decimal places.',1;
    IF @TargetSlotId IS NULL OR @TargetSlotId<=0 THROW 53224,'Target Slot is required.',1;
    IF @ReceivedBy IS NULL THROW 53225,'ReceivedBy is required.',1;
    IF @IdempotencyKey IS NULL THROW 53226,'IdempotencyKey is required.',1;
    SET @ReceivedAtUtc=ISNULL(@ReceivedAtUtc,SYSUTCDATETIME());

    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey)
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine rl
                  JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
                  WHERE rl.IdempotencyKey=@IdempotencyKey AND rl.SiteCode=@SiteCode
                    AND r.ReceiptNo=@ReceiptNo AND rl.TargetSlotId=@TargetSlotId
                    AND rl.QrPayload=@QrPayload AND rl.ReceivedQty=@Quantity)
        BEGIN
            SELECT TOP(1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,
                   ComponentLotId,MaterialLotId,ReceivedQty
            FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
            RETURN;
        END;
        THROW 53233,'This IdempotencyKey was already used by a different receiving request.',1;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=1;

        DECLARE @ComponentLotId bigint,@MaterialLotId bigint,@PartNo nvarchar(100),
            @LotSite nvarchar(30),@IssuedQty decimal(18,3),@ReceivedQty decimal(18,3),
            @ReceiptId bigint,@ReceiptLineId bigint,@TxnId bigint,@POId bigint;

        SELECT @ComponentLotId=ComponentLotId,@MaterialLotId=MaterialLotId,
               @PartNo=PartNo,@LotSite=SiteCode,@IssuedQty=IssuedQty,@ReceivedQty=ReceivedQty
        FROM MES.FVN_ComponentLot WITH(UPDLOCK,HOLDLOCK)
        WHERE QrPayload=@QrPayload AND Status IN('ISSUED','PARTIALLY_RECEIVED');
        IF @ComponentLotId IS NULL
        BEGIN
            IF EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptLine rl
                      JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
                      WHERE rl.IdempotencyKey=@IdempotencyKey AND rl.SiteCode=@SiteCode
                        AND r.ReceiptNo=@ReceiptNo AND rl.TargetSlotId=@TargetSlotId
                        AND rl.QrPayload=@QrPayload AND rl.ReceivedQty=@Quantity)
            BEGIN
                COMMIT TRANSACTION;
                EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
                SELECT TOP(1) ComponentReceiptId,ComponentReceiptLineId,InventoryTransactionId,
                       ComponentLotId,MaterialLotId,ReceivedQty
                FROM MES.FVN_ComponentReceiptLine WHERE IdempotencyKey=@IdempotencyKey;
                RETURN;
            END;
            THROW 53227,'QR is not a valid active MES component LOT label.',1;
        END;
        IF @LotSite<>@SiteCode THROW 53228,'QR SiteCode does not match receiving site.',1;
        IF @MaterialLotId IS NULL THROW 53229,'Component LOT is not linked to canonical MES MaterialLot.',1;
        IF @ReceivedQty+@Quantity>@IssuedQty
            THROW 53230,'Receive quantity exceeds the remaining issued quantity.',1;

        SELECT @POId=h.PurchaseOrderId
        FROM MES.FVN_ComponentPurchaseOrder h
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderId=h.PurchaseOrderId
        WHERE l.PurchaseOrderLineId=(SELECT PurchaseOrderLineId FROM MES.FVN_ComponentLot WHERE ComponentLotId=@ComponentLotId);

        IF NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation
                      WHERE SiteCode=@SiteCode AND SlotId=@TargetSlotId AND IsPrimary=1 AND IsActive=1)
            THROW 53232,'Target Slot has no active primary MES location mapping for this Site.',1;

        SELECT @ReceiptId=ComponentReceiptId
        FROM MES.FVN_ComponentReceipt WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND ReceiptNo=@ReceiptNo;
        IF @ReceiptId IS NULL
        BEGIN
            INSERT MES.FVN_ComponentReceipt(SiteCode,ReceiptNo,ReceivedAtUtc,ReceivedBy,Status)
            VALUES(@SiteCode,@ReceiptNo,@ReceivedAtUtc,@ReceivedBy,'POSTED');
            SET @ReceiptId=SCOPE_IDENTITY();
        END;

        INSERT MES.FVN_ComponentReceiptLine
            (ComponentReceiptId,ComponentLotId,MaterialLotId,SiteCode,PartNo,ReceivedQty,
             TargetSlotId,IdempotencyKey,QrPayload,ReceivedAtUtc)
        VALUES(@ReceiptId,@ComponentLotId,@MaterialLotId,@SiteCode,@PartNo,@Quantity,
               @TargetSlotId,@IdempotencyKey,@QrPayload,@ReceivedAtUtc);
        SET @ReceiptLineId=SCOPE_IDENTITY();

        EXEC dbo.usp_FVN_PCTP_PostStockMovement
            @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@MaterialLotId,
            @MovementType='RECEIPT',@Quantity=@Quantity,@ReferenceType='COMPONENT_PO_RECEIPT',
            @IdempotencyKey=@IdempotencyKey,@ActorCode=@ReceivedBy,
            @InventoryTransactionId=@TxnId OUTPUT,@ToSlotId=@TargetSlotId,
            @ToStockState='AVAILABLE',@ReferenceNo=@ReceiptNo,
            @ReferenceLineNo=@ReceiptLineId,@TransactionAtUtc=@ReceivedAtUtc;

        UPDATE MES.FVN_ComponentReceiptLine
           SET InventoryTransactionId=@TxnId
        WHERE ComponentReceiptLineId=@ReceiptLineId;

        UPDATE MES.FVN_ComponentLot
           SET ReceivedQty=ReceivedQty+@Quantity,
               Status=CASE WHEN ReceivedQty+@Quantity>=IssuedQty THEN 'RECEIVED' ELSE 'PARTIALLY_RECEIVED' END
        WHERE ComponentLotId=@ComponentLotId;

        UPDATE MES.FVN_MaterialLot SET LotStatus='AVAILABLE'
        WHERE MaterialLotId=@MaterialLotId AND LotStatus IN('BLOCKED','RECEIVED');

        UPDATE l SET ReceivedQty=l.ReceivedQty+@Quantity
        FROM MES.FVN_ComponentPurchaseOrderLine l
        JOIN MES.FVN_ComponentLot c ON c.PurchaseOrderLineId=l.PurchaseOrderLineId
        WHERE c.ComponentLotId=@ComponentLotId;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId=@POId,@ActorCode=@ReceivedBy;
        EXEC MES.usp_FVN_ComponentLot_ReceiveHandlingUnit
            @ComponentLotId=@ComponentLotId,@Quantity=@Quantity,@Actor=@ReceivedBy,
            @ReceiptLineId=@ReceiptLineId,@IdempotencyKey=@IdempotencyKey,
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @ReceivedLabelId=@ReceivedLabelId,@ReceivedQr=@ReceivedQr,
            @RemainderLabelId=@RemainderLabelId,@RemainderQr=@RemainderQr;

        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
        COMMIT TRANSACTION;

        SELECT @ReceiptId AS ComponentReceiptId,@ReceiptLineId AS ComponentReceiptLineId,
               @TxnId AS InventoryTransactionId,@ComponentLotId AS ComponentLotId,
               @MaterialLotId AS MaterialLotId,@Quantity AS ReceivedQty;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_COMPONENT_RECEIPT_POST',@value=0;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ---------- A8. ComponentPO_HuLifecycle: sửa RECEIPT_SPLIT theo mốc (không phụ thuộc xuống dòng) ---------- */
DECLARE @HlDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_HuLifecycle',N'P'));
IF @HlDef IS NOT NULL
BEGIN
    DECLARE @sHl int=CHARINDEX(N'JOIN #Root r ON r.HandlingUnitId=a.SourceHandlingUnitId',@HlDef);
    IF @sHl>0
    BEGIN
        DECLARE @eHl int=CHARINDEX(N'WHERE a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId;',@HlDef,@sHl);
        IF @eHl=0 THROW 66911,N'Lệch mốc RECEIPT_SPLIT trong ComponentPO_HuLifecycle.',1;
        SET @eHl=@eHl+LEN(N'WHERE a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId;');
        SET @HlDef=STUFF(@HlDef,@sHl,@eHl-@sHl,
            N'JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=a.ComponentLotId JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId WHERE l.PurchaseOrderId=@PurchaseOrderId AND a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId;');
        DECLARE @cp int=1,@u nvarchar(max)=UPPER(@HlDef),@foundCreate int=0,@q int;
        WHILE 1=1
        BEGIN
            SET @cp=CHARINDEX(N'CREATE',@u,@cp);
            IF @cp=0 BREAK;
            SET @q=@cp+6;
            WHILE SUBSTRING(@u,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
            IF SUBSTRING(@u,@q,4)=N'PROC' BEGIN SET @foundCreate=@cp; BREAK; END;
            SET @cp+=6;
        END;
        IF @foundCreate>0 SET @HlDef=STUFF(@HlDef,@foundCreate,6,N'ALTER');
        EXEC sys.sp_executesql @HlDef;
    END;
END;
GO

/* ---------- A9. Hủy/đóng thiếu ComponentLot -> chuyển HU AWAITING_RECEIPT sang VOID ---------- */
ALTER PROCEDURE MES.usp_FVN_ComponentLot_Void
    @ComponentLotId bigint,
    @ActorCode      nvarchar(100),
    @Reason         nvarchar(300),
    @CorrelationId  uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ComponentLotId IS NULL OR @ComponentLotId <= 0 THROW 54380, 'ComponentLotId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54381, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54382, 'Recall reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LotNo nvarchar(120), @LotStatus varchar(20), @Recv decimal(18,3),
                @Qty decimal(18,3), @LineNo int, @LineId bigint, @Ev nvarchar(500), @StatusCode int, @HuId bigint, @HuKey nvarchar(180);
        SELECT @LineId = c.PurchaseOrderLineId, @POId = l.PurchaseOrderId, @LineNo = l.[LineNo]
          FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
         WHERE c.ComponentLotId = @ComponentLotId;
        IF @POId IS NULL THROW 54383, 'Component LOT was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54384, 'Only a LOT of a RELEASED or PARTIALLY_RECEIVED order can be recalled.', 1;
        SELECT @LotNo = LotNo, @LotStatus = Status, @Recv = ReceivedQty, @Qty = IssuedQty, @HuId = HandlingUnitId
          FROM MES.FVN_ComponentLot WITH (UPDLOCK, HOLDLOCK) WHERE ComponentLotId = @ComponentLotId;
        IF @LotStatus <> 'ISSUED' OR @Recv <> 0
            THROW 54385, 'Only a LOT with nothing received can be recalled (a received LOT needs a return / receipt reversal).', 1;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED' WHERE ComponentLotId = @ComponentLotId;

        IF @HuId IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HuId AND LifecycleState='AWAITING_RECEIPT')
        BEGIN
            SET @HuKey = CONCAT(N'M384-LOT-VOID-', CONVERT(nvarchar(20), @ComponentLotId), N'-', CONVERT(nvarchar(20), @HuId));
            EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@HuId,@ToState='VOID',@EventType='VOIDED',
                 @IdempotencyKey=@HuKey,@ActorCode=@ActorCode,@OperationId=NULL,@OperationLineId=NULL,
                 @SourceDocumentType=N'COMPONENT_LOT_VOID',@SourceDocumentId=@ComponentLotId,@ReturnResult=0;
        END;

        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' ', @LotNo, N' (', CONVERT(nvarchar(40), @Qty), N'): ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, @StatusCode, 'LOT_VOID', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @ComponentLotId AS ComponentLotId, @LotNo AS LotNo, @Qty AS VoidedQty, @POId AS PurchaseOrderId, @LineId AS PurchaseOrderLineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentPO_Transition
    @PurchaseOrderId bigint,
    @FromStatus int,
    @ToStatus int,
    @ActorCode nvarchar(100),
    @Reason nvarchar(500)=NULL,
    @CorrelationId uniqueidentifier=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 54330,'PurchaseOrderId is required.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 54331,'ActorCode is required.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_sys_WorkflowTransitions
        WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1)
        THROW 54332,'Transition is not configured in the shared workflow table.',1;
    IF @ToStatus IN(30,40)
        THROW 54333,'Receipt-driven statuses are posted by component receipt and cannot be set manually.',1;
    IF @ToStatus=900 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
        THROW 54334,'Cancel reason is required.',1;
    IF @ToStatus=50 AND @FromStatus=30 AND NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
        THROW 54335,'Short-close reason is required.',1;

    DECLARE @Status varchar(20),@Action nvarchar(80),@Lots int=0,@Note nvarchar(500),@VoidHu bigint,@VoidLot bigint,@VoidKey nvarchar(180);
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status=Status FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
        WHERE PurchaseOrderId=@PurchaseOrderId;
        IF @Status IS NULL THROW 54336,'Component purchase order was not found.',1;
        IF MES.fn_FVN_ComponentPoStatusCode(@Status)<>@FromStatus
            THROW 54337,'Order state has changed; reload and retry.',1;
        SELECT TOP (1) @Action=ActionName FROM dbo.FVN_sys_WorkflowTransitions
        WHERE ProcessCode='MES_COMPONENT_PO' AND FromStatus=@FromStatus AND ToStatus=@ToStatus AND IsActive=1
        ORDER BY Id;

        IF @ToStatus=10
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId=@PurchaseOrderId)
                THROW 54338,'Cannot validate an order without lines.',1;
            IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine l
                      WHERE l.PurchaseOrderId=@PurchaseOrderId AND NOT EXISTS(
                        SELECT 1 FROM IFS.FVN_InventoryPart p WHERE p.SiteCode=l.SiteCode AND p.PartNo=l.PartNo))
                THROW 54339,'A PartNo of the order no longer exists in the IFS part master.',1;
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder h
                      JOIN MES.FVN_SupplierIdentity s ON s.SupplierCode=h.SupplierCode
                      WHERE h.PurchaseOrderId=@PurchaseOrderId)
                THROW 54340,'Supplier identity of the order does not exist.',1;
            UPDATE MES.FVN_ComponentPurchaseOrder SET Status='VALIDATED',
                   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
            WHERE PurchaseOrderId=@PurchaseOrderId;
        END
        ELSE IF @ToStatus=20
        BEGIN
            EXEC MES.usp_FVN_ComponentPO_Release @PurchaseOrderId=@PurchaseOrderId,@ReleasedBy=@ActorCode;
            SELECT @Lots=COUNT(*) FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
            WHERE l.PurchaseOrderId=@PurchaseOrderId;
        END
        ELSE IF @ToStatus=50
        BEGIN
            DECLARE @CloseNote nvarchar(500)=ISNULL(@Reason,N'');
            DECLARE vc CURSOR LOCAL FAST_FORWARD FOR
                SELECT DISTINCT c.ComponentLotId,c.HandlingUnitId
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=c.HandlingUnitId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND lc.LifecycleState='AWAITING_RECEIPT'
                  AND ((c.ReceivedQty=0 AND c.Status='ISSUED') OR c.Status='PARTIALLY_RECEIVED');
            OPEN vc; FETCH NEXT FROM vc INTO @VoidLot,@VoidHu;
            WHILE @@FETCH_STATUS=0
            BEGIN
                SET @VoidKey=CONCAT(N'M384-PO-CLOSE-VOID-',CONVERT(nvarchar(20),@PurchaseOrderId),N'-',CONVERT(nvarchar(20),@VoidHu));
                EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@VoidHu,@ToState='VOID',@EventType='VOIDED',
                     @IdempotencyKey=@VoidKey,@ActorCode=@ActorCode,@OperationId=NULL,@OperationLineId=NULL,
                     @SourceDocumentType=N'COMPONENT_PO_CLOSE',@SourceDocumentId=@PurchaseOrderId,@ReturnResult=0;
                FETCH NEXT FROM vc INTO @VoidLot,@VoidHu;
            END;
            CLOSE vc; DEALLOCATE vc;

            UPDATE c SET Status='CANCELLED'
            FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
            WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0 AND c.Status='ISSUED';
            UPDATE c SET OriginalIssuedQty=ISNULL(c.OriginalIssuedQty,c.IssuedQty),IssuedQty=c.ReceivedQty,Status='RECEIVED'
            FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
            WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.Status='PARTIALLY_RECEIVED';
            UPDATE MES.FVN_ComponentPurchaseOrderLine
               SET ShortClosedQty=ShortClosedQty+(OrderQty-ReceivedQty-ShortClosedQty),
                   ShortCloseReason=LEFT(@CloseNote,500),ShortClosedBy=@ActorCode,ShortClosedAtUtc=SYSUTCDATETIME()
            WHERE PurchaseOrderId=@PurchaseOrderId AND OrderQty-ReceivedQty-ShortClosedQty>0;
            SET @Note=CASE WHEN @Reason IS NULL THEN NULL ELSE N'[CLOSE] '+@Reason END;
            UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CLOSED',
                   Remarks=LEFT(CONCAT(Remarks+N' | ',@Note),500),
                   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
            WHERE PurchaseOrderId=@PurchaseOrderId;
        END
        ELSE IF @ToStatus=900
        BEGIN
            IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine
                      WHERE PurchaseOrderId=@PurchaseOrderId AND ReceivedQty>0)
                THROW 54341,'An order that already received quantity cannot be cancelled; use short close.',1;
            DECLARE cc CURSOR LOCAL FAST_FORWARD FOR
                SELECT DISTINCT c.ComponentLotId,c.HandlingUnitId
                FROM MES.FVN_ComponentLot c
                JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=c.HandlingUnitId
                WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0 AND lc.LifecycleState='AWAITING_RECEIPT';
            OPEN cc; FETCH NEXT FROM cc INTO @VoidLot,@VoidHu;
            WHILE @@FETCH_STATUS=0
            BEGIN
                SET @VoidKey=CONCAT(N'M384-PO-CANCEL-VOID-',CONVERT(nvarchar(20),@PurchaseOrderId),N'-',CONVERT(nvarchar(20),@VoidHu));
                EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@VoidHu,@ToState='VOID',@EventType='VOIDED',
                     @IdempotencyKey=@VoidKey,@ActorCode=@ActorCode,@OperationId=NULL,@OperationLineId=NULL,
                     @SourceDocumentType=N'COMPONENT_PO_CANCEL',@SourceDocumentId=@PurchaseOrderId,@ReturnResult=0;
                FETCH NEXT FROM cc INTO @VoidLot,@VoidHu;
            END;
            CLOSE cc; DEALLOCATE cc;

            UPDATE c SET Status='CANCELLED'
            FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
            WHERE l.PurchaseOrderId=@PurchaseOrderId AND c.ReceivedQty=0;
            UPDATE MES.FVN_ComponentPurchaseOrder SET Status='CANCELLED',
                   CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,
                   Remarks=LEFT(CONCAT(Remarks+N' | ',N'[CANCEL] '+@Reason),500),
                   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
            WHERE PurchaseOrderId=@PurchaseOrderId;
        END
        ELSE THROW 54342,'Unsupported component PO target status.',1;

        INSERT MES.FVN_ComponentPoWorkflowEvent(PurchaseOrderId,ProcessCode,FromStatus,ToStatus,ActionName,
            Reason,ActorCode,CorrelationId)
        VALUES(@PurchaseOrderId,'MES_COMPONENT_PO',@FromStatus,@ToStatus,@Action,@Reason,@ActorCode,@CorrelationId);
        COMMIT TRANSACTION;

        SELECT @PurchaseOrderId AS PurchaseOrderId,@FromStatus AS FromStatus,@ToStatus AS ToStatus,
               'MES_COMPONENT_PO' AS ProcessCode,@Lots AS LotsIssued;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','vc')>=0 CLOSE vc; IF CURSOR_STATUS('local','vc')>-3 DEALLOCATE vc;
        IF CURSOR_STATUS('local','cc')>=0 CLOSE cc; IF CURSOR_STATUS('local','cc')>-3 DEALLOCATE cc;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_ShortClose
    @PurchaseOrderLineId bigint,
    @ActorCode           nvarchar(100),
    @Reason              nvarchar(500),
    @CorrelationId       uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId <= 0 THROW 54370, 'PurchaseOrderLineId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54371, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54372, 'Short-close reason is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @LineNo int, @Outstanding decimal(18,3), @StatusCode int, @Ev nvarchar(500),
                @VoidHu bigint, @VoidKey nvarchar(180);
        SELECT @POId = PurchaseOrderId, @LineNo = [LineNo] FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @POId IS NULL THROW 54373, 'Component PO line was not found.', 1;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED')
            THROW 54374, 'Only a RELEASED or PARTIALLY_RECEIVED order can short-close a line.', 1;
        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SELECT @Outstanding = OrderQty - ReceivedQty - ShortClosedQty
          FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @Outstanding <= 0 THROW 54375, 'This line has no outstanding quantity to short-close.', 1;

        DECLARE sc CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT c.HandlingUnitId
            FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId = c.HandlingUnitId
            WHERE c.PurchaseOrderLineId = @PurchaseOrderLineId AND lc.LifecycleState = 'AWAITING_RECEIPT'
              AND ((c.ReceivedQty = 0 AND c.Status = 'ISSUED') OR c.Status = 'PARTIALLY_RECEIVED');
        OPEN sc; FETCH NEXT FROM sc INTO @VoidHu;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @VoidKey = CONCAT(N'M384-LINE-SHORT-VOID-', CONVERT(nvarchar(20), @PurchaseOrderLineId), N'-', CONVERT(nvarchar(20), @VoidHu));
            EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@VoidHu,@ToState='VOID',@EventType='VOIDED',
                 @IdempotencyKey=@VoidKey,@ActorCode=@ActorCode,@OperationId=NULL,@OperationLineId=NULL,
                 @SourceDocumentType=N'COMPONENT_PO_LINE_SHORT_CLOSE',@SourceDocumentId=@PurchaseOrderLineId,@ReturnResult=0;
            FETCH NEXT FROM sc INTO @VoidHu;
        END;
        CLOSE sc; DEALLOCATE sc;

        UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND ReceivedQty = 0 AND Status = 'ISSUED';
        UPDATE MES.FVN_ComponentLot SET OriginalIssuedQty = ISNULL(OriginalIssuedQty, IssuedQty), IssuedQty = ReceivedQty, Status = 'RECEIVED'
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'PARTIALLY_RECEIVED';

        UPDATE MES.FVN_ComponentPurchaseOrderLine
           SET ShortClosedQty = ShortClosedQty + @Outstanding, ShortCloseReason = @Reason,
               ShortClosedBy = @ActorCode, ShortClosedAtUtc = SYSUTCDATETIME()
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId = @POId, @ActorCode = @ActorCode;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @POId;
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' thieu ', CONVERT(nvarchar(40), @Outstanding), N': ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, MES.fn_FVN_ComponentPoStatusCode(@Status), 'LINE_SHORT_CLOSE', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT @POId AS PurchaseOrderId, @PurchaseOrderLineId AS PurchaseOrderLineId, @LineNo AS [LineNo],
               @Outstanding AS ShortClosedNow, MES.fn_FVN_ComponentPoStatusCode(@Status) AS PoStatusCode;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','sc')>=0 CLOSE sc; IF CURSOR_STATUS('local','sc')>-3 DEALLOCATE sc;
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* =====================================================================
   PHẦN B — CHUẨN HÓA CẤU HÌNH TEM (UNIFIED_LABEL_STANDARD §2, §6, §10)
   ===================================================================== */

/* ---------- B1. Uom trên FVN_HandlingUnitContent + PackageSpec snapshot trên FVN_HandlingUnit ---------- */
IF COL_LENGTH(N'MES.FVN_HandlingUnitContent',N'Uom') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitContent ADD Uom nvarchar(20) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUContent_UomClean' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
    ALTER TABLE MES.FVN_HandlingUnitContent WITH CHECK ADD CONSTRAINT CK_FVN_HUContent_UomClean
        CHECK(Uom IS NULL OR (LEN(LTRIM(RTRIM(Uom)))>0 AND Uom=LTRIM(RTRIM(Uom))));
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecCode') IS NULL
    ALTER TABLE MES.FVN_HandlingUnit ADD PackageSpecCode nvarchar(40) NULL;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecVersion') IS NULL
    ALTER TABLE MES.FVN_HandlingUnit ADD PackageSpecVersion nvarchar(40) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HandlingUnit_PackageSpecPair' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnit'))
    ALTER TABLE MES.FVN_HandlingUnit WITH CHECK ADD CONSTRAINT CK_FVN_HandlingUnit_PackageSpecPair
        CHECK((PackageSpecCode IS NULL AND PackageSpecVersion IS NULL)
           OR (PackageSpecCode IS NOT NULL AND PackageSpecVersion IS NOT NULL
               AND LEN(LTRIM(RTRIM(PackageSpecCode)))>0 AND LEN(LTRIM(RTRIM(PackageSpecVersion)))>0));
GO

/* ---------- B2. Master MES.FVN_PackagingSpec (UNIFIED_LABEL_STANDARD §2.3) ---------- */
IF OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NULL
    CREATE TABLE MES.FVN_PackagingSpec
    (
        PackagingSpecId     bigint IDENTITY(1,1) NOT NULL,
        SiteCode            nvarchar(30)  NOT NULL,
        SpecCode            nvarchar(40)  NOT NULL,
        SpecVersion         nvarchar(40)  NOT NULL,
        PartNo              nvarchar(100) NOT NULL,
        LabelCategory       varchar(10)   NOT NULL,
        SupplierCode        nvarchar(60)  NOT NULL CONSTRAINT DF_FVN_PackagingSpec_Supplier DEFAULT(N''),
        CustomerCode        nvarchar(60)  NOT NULL CONSTRAINT DF_FVN_PackagingSpec_Customer DEFAULT(N''),
        Uom                 nvarchar(20)  NOT NULL,
        UnitsPerCarton      decimal(19,6) NOT NULL,
        CartonsPerPallet    int           NULL,
        MinCloseQty         decimal(19,6) NULL,
        MaxCloseQty         decimal(19,6) NULL,
        AllowPartialCarton  bit           NOT NULL CONSTRAINT DF_FVN_PackagingSpec_Partial DEFAULT(1),
        AllowMultiLotCarton bit           NOT NULL CONSTRAINT DF_FVN_PackagingSpec_MultiLotCarton DEFAULT(0),
        AllowMultiLotPallet bit           NOT NULL CONSTRAINT DF_FVN_PackagingSpec_MultiLotPallet DEFAULT(1),
        EffectiveFromUtc    datetime2(3)  NOT NULL,
        EffectiveToUtc      datetime2(3)  NULL,
        IsActive            bit           NOT NULL CONSTRAINT DF_FVN_PackagingSpec_Active DEFAULT(1),
        Notes               nvarchar(400) NULL,
        CreatedBy           nvarchar(128) NOT NULL,
        CreatedAtUtc        datetime2(3)  NOT NULL CONSTRAINT DF_FVN_PackagingSpec_CreatedAt DEFAULT(SYSUTCDATETIME()),
        UpdatedBy           nvarchar(128) NULL,
        UpdatedAtUtc        datetime2(3)  NULL,
        CONSTRAINT PK_FVN_PackagingSpec PRIMARY KEY(PackagingSpecId),
        CONSTRAINT UQ_FVN_PackagingSpec_CodeVer UNIQUE(SiteCode,SpecCode,SpecVersion),
        CONSTRAINT FK_FVN_PackagingSpec_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_PackagingSpec_Category CHECK(LabelCategory IN('COMPONENT','WIP','FG')),
        CONSTRAINT CK_FVN_PackagingSpec_Qty CHECK(UnitsPerCarton>0 AND (CartonsPerPallet IS NULL OR CartonsPerPallet>0)
                                               AND (MinCloseQty IS NULL OR MinCloseQty>0)
                                               AND (MaxCloseQty IS NULL OR MaxCloseQty>0)
                                               AND (MinCloseQty IS NULL OR MaxCloseQty IS NULL OR MinCloseQty<=MaxCloseQty)),
        CONSTRAINT CK_FVN_PackagingSpec_Dates CHECK(EffectiveToUtc IS NULL OR EffectiveToUtc>EffectiveFromUtc),
        CONSTRAINT CK_FVN_PackagingSpec_CleanText CHECK(LEN(LTRIM(RTRIM(SpecCode)))>0 AND LEN(LTRIM(RTRIM(SpecVersion)))>0
                                                     AND LEN(LTRIM(RTRIM(PartNo)))>0 AND LEN(LTRIM(RTRIM(Uom)))>0)
    );
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_PackagingSpec_Lookup' AND object_id=OBJECT_ID(N'MES.FVN_PackagingSpec'))
    CREATE INDEX IX_FVN_PackagingSpec_Lookup
        ON MES.FVN_PackagingSpec(SiteCode,PartNo,LabelCategory,IsActive,EffectiveFromUtc DESC)
        INCLUDE(SpecCode,SpecVersion,SupplierCode,CustomerCode,Uom,UnitsPerCarton,CartonsPerPallet,AllowPartialCarton,AllowMultiLotCarton,AllowMultiLotPallet,EffectiveToUtc);
GO

IF OBJECT_ID(N'MES.usp_FVN_PackagingSpec_Upsert',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_PackagingSpec_Upsert AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_PackagingSpec_Upsert
    @SiteCode nvarchar(30),@SpecCode nvarchar(40),@SpecVersion nvarchar(40),
    @PartNo nvarchar(100),@LabelCategory varchar(10),
    @SupplierCode nvarchar(60)=N'',@CustomerCode nvarchar(60)=N'',
    @Uom nvarchar(20),@UnitsPerCarton decimal(19,6),@CartonsPerPallet int=NULL,
    @MinCloseQty decimal(19,6)=NULL,@MaxCloseQty decimal(19,6)=NULL,
    @AllowPartialCarton bit=1,@AllowMultiLotCarton bit=0,@AllowMultiLotPallet bit=1,
    @EffectiveFromUtc datetime2(3)=NULL,@EffectiveToUtc datetime2(3)=NULL,
    @IsActive bit=1,@Notes nvarchar(400)=NULL,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @SpecCode=NULLIF(LTRIM(RTRIM(@SpecCode)),N'');
    SET @SpecVersion=NULLIF(LTRIM(RTRIM(@SpecVersion)),N'');
    SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
    SET @LabelCategory=UPPER(NULLIF(LTRIM(RTRIM(@LabelCategory)),N''));
    SET @SupplierCode=ISNULL(LTRIM(RTRIM(@SupplierCode)),N'');
    SET @CustomerCode=ISNULL(LTRIM(RTRIM(@CustomerCode)),N'');
    SET @Uom=NULLIF(LTRIM(RTRIM(@Uom)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @EffectiveFromUtc=ISNULL(@EffectiveFromUtc,SYSUTCDATETIME());
    IF @SiteCode IS NULL OR @SpecCode IS NULL OR @SpecVersion IS NULL OR @PartNo IS NULL OR @Uom IS NULL OR @ActorCode IS NULL
        THROW 66920,N'SiteCode, SpecCode, SpecVersion, PartNo, Uom và ActorCode là bắt buộc.',1;
    IF @LabelCategory NOT IN('COMPONENT','WIP','FG')
        THROW 66921,N'LabelCategory phải là COMPONENT, WIP hoặc FG.',1;
    IF @UnitsPerCarton IS NULL OR @UnitsPerCarton<=0
        THROW 66922,N'UnitsPerCarton phải > 0.',1;
    IF @IsActive=1 AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 66923,N'PartNo không tồn tại trong master IFS của Site.',1;
    IF @EffectiveToUtc IS NOT NULL AND @EffectiveToUtc<=@EffectiveFromUtc
        THROW 66924,N'EffectiveToUtc phải lớn hơn EffectiveFromUtc.',1;
    IF @MinCloseQty IS NOT NULL AND @MaxCloseQty IS NOT NULL AND @MinCloseQty>@MaxCloseQty
        THROW 66925,N'MinCloseQty không được lớn hơn MaxCloseQty.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Id bigint;
        SELECT @Id=PackagingSpecId FROM MES.FVN_PackagingSpec WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND SpecCode=@SpecCode AND SpecVersion=@SpecVersion;
        IF @Id IS NULL
        BEGIN
            INSERT MES.FVN_PackagingSpec(SiteCode,SpecCode,SpecVersion,PartNo,LabelCategory,SupplierCode,CustomerCode,Uom,
                UnitsPerCarton,CartonsPerPallet,MinCloseQty,MaxCloseQty,AllowPartialCarton,AllowMultiLotCarton,AllowMultiLotPallet,
                EffectiveFromUtc,EffectiveToUtc,IsActive,Notes,CreatedBy)
            VALUES(@SiteCode,@SpecCode,@SpecVersion,@PartNo,@LabelCategory,@SupplierCode,@CustomerCode,@Uom,
                @UnitsPerCarton,@CartonsPerPallet,@MinCloseQty,@MaxCloseQty,ISNULL(@AllowPartialCarton,1),ISNULL(@AllowMultiLotCarton,0),ISNULL(@AllowMultiLotPallet,1),
                @EffectiveFromUtc,@EffectiveToUtc,ISNULL(@IsActive,1),@Notes,@ActorCode);
            SET @Id=SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE MES.FVN_PackagingSpec
               SET PartNo=@PartNo,LabelCategory=@LabelCategory,SupplierCode=@SupplierCode,CustomerCode=@CustomerCode,Uom=@Uom,
                   UnitsPerCarton=@UnitsPerCarton,CartonsPerPallet=@CartonsPerPallet,MinCloseQty=@MinCloseQty,MaxCloseQty=@MaxCloseQty,
                   AllowPartialCarton=ISNULL(@AllowPartialCarton,1),AllowMultiLotCarton=ISNULL(@AllowMultiLotCarton,0),
                   AllowMultiLotPallet=ISNULL(@AllowMultiLotPallet,1),EffectiveFromUtc=@EffectiveFromUtc,EffectiveToUtc=@EffectiveToUtc,
                   IsActive=ISNULL(@IsActive,1),Notes=@Notes,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
             WHERE PackagingSpecId=@Id;
        END;
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_PackagingSpec WHERE PackagingSpecId=@Id;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_PackagingSpec_Resolve',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_PackagingSpec_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_PackagingSpec_Resolve
    @SiteCode nvarchar(30),@PartNo nvarchar(100),@LabelCategory varchar(10),
    @SupplierCode nvarchar(60)=N'',@CustomerCode nvarchar(60)=N'',@AsOfUtc datetime2(3)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
    SET @LabelCategory=UPPER(NULLIF(LTRIM(RTRIM(@LabelCategory)),N''));
    SET @SupplierCode=ISNULL(LTRIM(RTRIM(@SupplierCode)),N'');
    SET @CustomerCode=ISNULL(LTRIM(RTRIM(@CustomerCode)),N'');
    SET @AsOfUtc=ISNULL(@AsOfUtc,SYSUTCDATETIME());
    IF @SiteCode IS NULL OR @PartNo IS NULL OR @LabelCategory NOT IN('COMPONENT','WIP','FG')
        THROW 66926,N'SiteCode, PartNo và LabelCategory hợp lệ là bắt buộc.',1;

    /* Ưu tiên cấu hình khớp đúng Supplier/Customer hơn bản chung (N''), rồi mới nhất theo EffectiveFromUtc. */
    SELECT TOP(1) *
    FROM MES.FVN_PackagingSpec s
    WHERE s.SiteCode=@SiteCode AND s.PartNo=@PartNo AND s.LabelCategory=@LabelCategory
      AND s.IsActive=1
      AND s.SupplierCode IN(@SupplierCode,N'')
      AND s.CustomerCode IN(@CustomerCode,N'')
      AND s.EffectiveFromUtc<=@AsOfUtc
      AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>@AsOfUtc)
    ORDER BY (CASE WHEN s.SupplierCode<>N'' AND s.SupplierCode=@SupplierCode THEN 2 ELSE 0 END)
           + (CASE WHEN s.CustomerCode<>N'' AND s.CustomerCode=@CustomerCode THEN 1 ELSE 0 END) DESC,
             s.EffectiveFromUtc DESC, s.PackagingSpecId DESC;
END;
GO

/* ---------- B3. Quan hệ cha-con PALLET-CARTON (UNIFIED_LABEL_STANDARD §6) ---------- */
IF OBJECT_ID(N'MES.FVN_HandlingUnitRelation',N'U') IS NULL
    CREATE TABLE MES.FVN_HandlingUnitRelation
    (
        RelationId           bigint IDENTITY(1,1) NOT NULL,
        SiteCode             nvarchar(30)  NOT NULL,
        ParentHandlingUnitId bigint        NOT NULL,
        ChildHandlingUnitId  bigint        NOT NULL,
        RelationType         varchar(16)   NOT NULL CONSTRAINT DF_FVN_HURelation_Type DEFAULT('CONTAINS'),
        IsCurrent            bit           NOT NULL CONSTRAINT DF_FVN_HURelation_Current DEFAULT(1),
        LinkedAtUtc          datetime2(3)  NOT NULL CONSTRAINT DF_FVN_HURelation_LinkedAt DEFAULT(SYSUTCDATETIME()),
        LinkedBy             nvarchar(128) NOT NULL,
        UnlinkedAtUtc        datetime2(3)  NULL,
        UnlinkedBy           nvarchar(128) NULL,
        OperationId          bigint        NULL,
        IdempotencyKey       nvarchar(180) NOT NULL,
        CONSTRAINT PK_FVN_HURelation PRIMARY KEY(RelationId),
        CONSTRAINT UQ_FVN_HURelation_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT FK_FVN_HURelation_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT FK_FVN_HURelation_Parent FOREIGN KEY(ParentHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HURelation_Child FOREIGN KEY(ChildHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HURelation_Operation FOREIGN KEY(OperationId) REFERENCES MES.FVN_HandlingUnitOperation(OperationId),
        CONSTRAINT CK_FVN_HURelation_Type CHECK(RelationType IN('CONTAINS')),
        CONSTRAINT CK_FVN_HURelation_NotSelf CHECK(ParentHandlingUnitId<>ChildHandlingUnitId),
        CONSTRAINT CK_FVN_HURelation_State CHECK((IsCurrent=1 AND UnlinkedAtUtc IS NULL) OR (IsCurrent=0 AND UnlinkedAtUtc IS NOT NULL))
    );
GO
/* Invariant §6: một carton chỉ có tối đa một parent pallet hiện tại. */
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_HURelation_CurrentChild' AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnitRelation'))
    CREATE UNIQUE INDEX UX_FVN_HURelation_CurrentChild ON MES.FVN_HandlingUnitRelation(ChildHandlingUnitId) WHERE IsCurrent=1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HURelation_ParentCurrent' AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnitRelation'))
    CREATE INDEX IX_FVN_HURelation_ParentCurrent ON MES.FVN_HandlingUnitRelation(ParentHandlingUnitId,IsCurrent) INCLUDE(ChildHandlingUnitId,LinkedAtUtc);
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Pack',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Pack AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Pack
    @ParentHandlingUnitId bigint,@ChildHandlingUnitId bigint,@ActorCode nvarchar(128),
    @IdempotencyKey nvarchar(180),@OperationId bigint=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @ParentHandlingUnitId IS NULL OR @ChildHandlingUnitId IS NULL OR @ParentHandlingUnitId=@ChildHandlingUnitId
       OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 66930,N'ParentHandlingUnitId, ChildHandlingUnitId (khác nhau), ActorCode và IdempotencyKey là bắt buộc.',1;

    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;
        DECLARE @ExParent bigint,@ExChild bigint,@ExId bigint;
        SELECT @ExId=RelationId,@ExParent=ParentHandlingUnitId,@ExChild=ChildHandlingUnitId
        FROM MES.FVN_HandlingUnitRelation WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey;
        IF @ExId IS NOT NULL
        BEGIN
            IF @ExParent<>@ParentHandlingUnitId OR @ExChild<>@ChildHandlingUnitId
                THROW 66931,N'IdempotencyKey đã dùng cho quan hệ pack khác.',1;
            IF @own=1 COMMIT TRANSACTION;
            SELECT * FROM MES.FVN_HandlingUnitRelation WHERE RelationId=@ExId;
            RETURN;
        END;

        DECLARE @PSite nvarchar(30),@PType varchar(16),@PLife varchar(24),@CSite nvarchar(30),@CType varchar(16),@CLife varchar(24);
        SELECT @PSite=h.SiteCode,@PType=h.HandlingUnitType,@PLife=lc.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@ParentHandlingUnitId;
        SELECT @CSite=h.SiteCode,@CType=h.HandlingUnitType,@CLife=lc.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@ChildHandlingUnitId;
        IF @PSite IS NULL OR @CSite IS NULL THROW 66932,N'Không tìm thấy HU cha hoặc HU con.',1;
        IF @PSite<>@CSite THROW 66933,N'HU cha và HU con phải cùng Site.',1;
        IF @PType<>'PALLET' THROW 66934,N'HU cha phải có HandlingUnitType = PALLET.',1;
        IF @CType NOT IN('BOX','RETURNABLE') THROW 66935,N'HU con phải là CARTON/BOX (hoặc RETURNABLE).',1;
        IF ISNULL(@PLife,'') IN('VOID','RETIRED','SHIPPED','CONSUMED') OR ISNULL(@CLife,'') IN('VOID','RETIRED','SHIPPED','CONSUMED')
            THROW 66936,N'Không được pack HU đã ở trạng thái kết thúc (VOID/RETIRED/SHIPPED/CONSUMED).',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelation WHERE ChildHandlingUnitId=@ChildHandlingUnitId AND IsCurrent=1)
            THROW 66937,N'Carton đã thuộc một pallet khác; phải unpack trước khi pack lại.',1;
        /* Invariant §2.2: không trộn nhiều PartNo trong cùng pallet. */
        IF EXISTS(SELECT 1 FROM (
            SELECT c.PartNo FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@ChildHandlingUnitId
            UNION
            SELECT c.PartNo FROM MES.FVN_HandlingUnitRelation r JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=r.ChildHandlingUnitId
            WHERE r.ParentHandlingUnitId=@ParentHandlingUnitId AND r.IsCurrent=1
            UNION
            SELECT c.PartNo FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@ParentHandlingUnitId
        ) x HAVING COUNT(DISTINCT x.PartNo)>1)
            THROW 66938,N'Không được pack khác PartNo vào cùng một pallet.',1;

        INSERT MES.FVN_HandlingUnitRelation(SiteCode,ParentHandlingUnitId,ChildHandlingUnitId,RelationType,IsCurrent,LinkedBy,OperationId,IdempotencyKey)
        VALUES(@PSite,@ParentHandlingUnitId,@ChildHandlingUnitId,'CONTAINS',1,@ActorCode,@OperationId,@IdempotencyKey);
        SET @ExId=SCOPE_IDENTITY();
        IF @own=1 COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_HandlingUnitRelation WHERE RelationId=@ExId;
    END TRY
    BEGIN CATCH
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Unpack',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Unpack AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Unpack
    @ChildHandlingUnitId bigint,@ActorCode nvarchar(128),@ParentHandlingUnitId bigint=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @ChildHandlingUnitId IS NULL OR @ActorCode IS NULL
        THROW 66940,N'ChildHandlingUnitId và ActorCode là bắt buộc.',1;
    UPDATE MES.FVN_HandlingUnitRelation
       SET IsCurrent=0,UnlinkedAtUtc=SYSUTCDATETIME(),UnlinkedBy=@ActorCode
     WHERE ChildHandlingUnitId=@ChildHandlingUnitId AND IsCurrent=1
       AND (@ParentHandlingUnitId IS NULL OR ParentHandlingUnitId=@ParentHandlingUnitId);
    IF @@ROWCOUNT=0 THROW 66941,N'Carton hiện không nằm trong pallet (hoặc sai pallet cha).',1;
    SELECT TOP(1) * FROM MES.FVN_HandlingUnitRelation WHERE ChildHandlingUnitId=@ChildHandlingUnitId ORDER BY RelationId DESC;
END;
GO

/* ---------- B4. Contract API §10.3-10.4: ResolveV1 & History theo LabelId ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Label_ResolveV1',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Label_ResolveV1 AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Label_ResolveV1
    @LabelId varchar(36),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @LabelId IS NULL
       OR @LabelId COLLATE Latin1_General_100_BIN2 NOT LIKE '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]' COLLATE Latin1_General_100_BIN2
        THROW 66950,N'LabelId phải là UUID hex chữ thường 36 ký tự.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId)
        THROW 66951,N'LabelId chưa từng được cấp.',1;

    DECLARE @HuId bigint,@HuSite nvarchar(30);
    SELECT @HuId=h.HandlingUnitId,@HuSite=h.SiteCode
    FROM MES.FVN_HandlingUnit h
    WHERE h.LabelId=@LabelId;
    IF @SiteCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId AND SiteCode=@SiteCode)
        THROW 66952,N'LabelId không thuộc Site được yêu cầu.',1;

    /* Result set 1: Header (§10.4) */
    SELECT li.LabelId,li.LabelCategory,li.LabelType,li.SiteCode,
           h.HandlingUnitId,h.QrPayload,h.HandlingUnitStatus,
           (SELECT MIN(c.PartNo) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=h.HandlingUnitId) AS PartNo,
           h.PackageSpecCode,h.PackageSpecVersion,
           ISNULL(lc.LifecycleState,'UNASSIGNED') AS LifecycleState,
           ph.LabelId AS ParentLabelId,
           li.IssuedAtUtc,
           COALESCE(lc.StateChangedAtUtc,h.CreatedAtUtc,li.IssuedAtUtc) AS UpdatedAtUtc
    FROM MES.FVN_LabelIdentity li
    LEFT JOIN MES.FVN_HandlingUnit h ON h.LabelId=li.LabelId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitRelation rel ON rel.ChildHandlingUnitId=h.HandlingUnitId AND rel.IsCurrent=1
    LEFT JOIN MES.FVN_HandlingUnit ph ON ph.HandlingUnitId=rel.ParentHandlingUnitId
    WHERE li.LabelId=@LabelId;

    /* Result set 2: contents[] theo từng LOT/Quantity/Uom */
    SELECT c.MaterialLotId,c.InternalLotNo AS LotNo,c.PackedQty AS Quantity,
           ISNULL(c.Uom,ip.UnitMeas) AS Uom,c.PartNo
    FROM MES.FVN_HandlingUnitContent c
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=c.PartNo
    WHERE c.HandlingUnitId=@HuId
    ORDER BY c.InternalLotNo,c.MaterialLotId;

    /* Result set 3: childLabelIds[] */
    SELECT ch.LabelId AS ChildLabelId,ch.HandlingUnitId AS ChildHandlingUnitId,
           ISNULL(clc.LifecycleState,'LEGACY_UNCLASSIFIED') AS LifecycleState,rel.LinkedAtUtc
    FROM MES.FVN_HandlingUnitRelation rel
    JOIN MES.FVN_HandlingUnit ch ON ch.HandlingUnitId=rel.ChildHandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle clc ON clc.HandlingUnitId=ch.HandlingUnitId
    WHERE rel.ParentHandlingUnitId=@HuId AND rel.IsCurrent=1
    ORDER BY rel.LinkedAtUtc,ch.HandlingUnitId;

    /* Result set 4: replacedByLabelIds[] (lineage từ split/merge & nhận một phần) */
    SELECT DISTINCT oh.LabelId AS ReplacedByLabelId,oh.HandlingUnitId AS ReplacedByHandlingUnitId,x.Reason
    FROM (
        SELECT dst.HandlingUnitId,CONVERT(varchar(24),op.OperationType) AS Reason
        FROM MES.FVN_HandlingUnitOperationLine src
        JOIN MES.FVN_HandlingUnitOperation op ON op.OperationId=src.OperationId AND op.OperationStatus='POSTED'
        JOIN MES.FVN_HandlingUnitOperationLine dst ON dst.OperationId=src.OperationId AND dst.LineRole='OUTPUT'
        WHERE src.HandlingUnitId=@HuId AND src.LineRole='SOURCE'
        UNION ALL
        SELECT a.ReceivedHandlingUnitId,'RECEIPT_PARTIAL_RECV'
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        WHERE a.SourceHandlingUnitId=@HuId AND a.ReceivedHandlingUnitId<>@HuId
        UNION ALL
        SELECT a.RemainderHandlingUnitId,'RECEIPT_PARTIAL_REM'
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        WHERE a.SourceHandlingUnitId=@HuId AND a.RemainderHandlingUnitId IS NOT NULL
    ) x
    JOIN MES.FVN_HandlingUnit oh ON oh.HandlingUnitId=x.HandlingUnitId
    WHERE oh.LabelId IS NOT NULL
    ORDER BY oh.HandlingUnitId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_Label_History',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Label_History AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Label_History
    @LabelId varchar(36),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @LabelId IS NULL
       OR @LabelId COLLATE Latin1_General_100_BIN2 NOT LIKE '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]' COLLATE Latin1_General_100_BIN2
        THROW 66953,N'LabelId phải là UUID hex chữ thường 36 ký tự.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId)
        THROW 66954,N'LabelId chưa từng được cấp.',1;
    IF @SiteCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId AND SiteCode=@SiteCode)
        THROW 66955,N'LabelId không thuộc Site được yêu cầu.',1;

    DECLARE @HuId bigint=(SELECT HandlingUnitId FROM MES.FVN_HandlingUnit WHERE LabelId=@LabelId);
    SELECT e.EventAtUtc,e.EventAxis,e.EventType,e.FromState,e.ToState,e.ActorCode,e.ReferenceDoc,e.RelatedLabelId,e.Detail
    FROM (
        SELECT li.IssuedAtUtc AS EventAtUtc,CONVERT(varchar(16),'IDENTITY') AS EventAxis,CONVERT(nvarchar(40),'LABEL_ALLOCATED') AS EventType,
               CAST(NULL AS varchar(24)) AS FromState,CAST('ALLOCATED' AS varchar(24)) AS ToState,
               li.IssuedBy AS ActorCode,li.IdempotencyKey AS ReferenceDoc,CAST(NULL AS varchar(36)) AS RelatedLabelId,
               CONCAT(li.LabelCategory,N'/',li.LabelType,N' @ ',li.SiteCode) AS Detail
        FROM MES.FVN_LabelIdentity li WHERE li.LabelId=@LabelId
        UNION ALL
        SELECT ev.OccurredAtUtc,'LIFECYCLE',ev.EventType,ev.FromState,ev.ToState,ev.ActorCode,
               CONCAT(COALESCE(ev.SourceDocumentType,N'HU'),N'#',COALESCE(CONVERT(nvarchar(30),ev.SourceDocumentId),N'')),
               NULL,CONCAT(N'Qty ',ev.QuantityBefore,N' -> ',ev.QuantityAfter)
        FROM MES.FVN_HandlingUnitLifecycleEvent ev WHERE ev.HandlingUnitId=@HuId
        UNION ALL
        SELECT COALESCE(p.PrintedAtUtc,p.RequestedAtUtc),'PRINT',p.PrintPurpose,NULL,p.PrintStatus,p.RequestedBy,
               CONCAT(N'LABEL_PRINT#',p.LabelPrintId),NULL,
               CONCAT(N'Tpl=',p.LabelTemplateCode,N'@',p.LabelTemplateVersion,N'; copies=',p.CopyCount,
                      CASE WHEN p.ReprintReason IS NULL THEN N'' ELSE CONCAT(N'; reason=',p.ReprintReason) END)
        FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.HandlingUnitId=@HuId
        UNION ALL
        SELECT r.LinkedAtUtc,'RELATION','PACKED_INTO_PALLET',NULL,NULL,r.LinkedBy,
               CONCAT(N'RELATION#',r.RelationId),
               CASE WHEN r.ChildHandlingUnitId=@HuId THEN ph.LabelId ELSE ch.LabelId END,
               CASE WHEN r.ChildHandlingUnitId=@HuId THEN N'AS_CHILD' ELSE N'AS_PARENT' END
        FROM MES.FVN_HandlingUnitRelation r
        LEFT JOIN MES.FVN_HandlingUnit ph ON ph.HandlingUnitId=r.ParentHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnit ch ON ch.HandlingUnitId=r.ChildHandlingUnitId
        WHERE r.ChildHandlingUnitId=@HuId OR r.ParentHandlingUnitId=@HuId
        UNION ALL
        SELECT r.UnlinkedAtUtc,'RELATION','UNPACKED_FROM_PALLET',NULL,NULL,r.UnlinkedBy,
               CONCAT(N'RELATION#',r.RelationId),
               CASE WHEN r.ChildHandlingUnitId=@HuId THEN ph.LabelId ELSE ch.LabelId END,
               CASE WHEN r.ChildHandlingUnitId=@HuId THEN N'AS_CHILD' ELSE N'AS_PARENT' END
        FROM MES.FVN_HandlingUnitRelation r
        LEFT JOIN MES.FVN_HandlingUnit ph ON ph.HandlingUnitId=r.ParentHandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnit ch ON ch.HandlingUnitId=r.ChildHandlingUnitId
        WHERE (r.ChildHandlingUnitId=@HuId OR r.ParentHandlingUnitId=@HuId) AND r.UnlinkedAtUtc IS NOT NULL
    ) e
    ORDER BY e.EventAtUtc DESC,e.EventAxis,e.EventType;
END;
GO

/* =====================================================================
   PHẦN C — VÁ CÁC ĐỊNH NGHĨA LIVE TỪ 05_MES\Diagnostics\Result
   ===================================================================== */

/* ---------- C1. 3 trigger lifecycle: gỡ OR h.QrPayload LIKE N'FVNFG|%' + thông báo HU FVN ---------- */
DECLARE @TName nvarchar(300),@TDef nvarchar(max),@TOrig nvarchar(max),@TUp nvarchar(max),@Tp int,@Tq int,@TFound int;
DECLARE tc384 CURSOR LOCAL FAST_FORWARD FOR
    SELECT v.Name FROM (VALUES
        (N'MES.tr_FVN_DeliveryAllocation_HULifecycle'),
        (N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle'),
        (N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle')) v(Name);
OPEN tc384; FETCH NEXT FROM tc384 INTO @TName;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @TDef=OBJECT_DEFINITION(OBJECT_ID(@TName,N'TR'));
    IF @TDef IS NOT NULL
    BEGIN
        SET @TOrig=@TDef;
        SET @TDef=REPLACE(@TDef,N'(h.QrPayload LIKE N''FVN|%'' OR h.QrPayload LIKE N''FVNFG|%'')',N'h.QrPayload LIKE N''FVN|%''');
        SET @TDef=REPLACE(@TDef,N'HU FVN-HU',N'HU FVN');
        IF @TDef<>@TOrig
        BEGIN
            IF CHARINDEX(N'FVNFG|',@TDef)>0 OR CHARINDEX(N'FVN-HU',@TDef)>0
                THROW 66960,N'Trigger lifecycle vẫn còn FVNFG| hoặc FVN-HU sau khi thay.',1;
            SET @TUp=UPPER(@TDef); SET @Tp=1; SET @TFound=0;
            WHILE 1=1
            BEGIN
                SET @Tp=CHARINDEX(N'CREATE',@TUp,@Tp);
                IF @Tp=0 BREAK;
                SET @Tq=@Tp+6;
                WHILE SUBSTRING(@TUp,@Tq,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Tq+=1;
                IF SUBSTRING(@TUp,@Tq,7)=N'TRIGGER' BEGIN SET @TFound=@Tp; BREAK; END;
                SET @Tp+=6;
            END;
            IF @TFound>0 SET @TDef=STUFF(@TDef,@TFound,6,N'ALTER');
            EXEC sys.sp_executesql @TDef;
        END;
    END;
    FETCH NEXT FROM tc384 INTO @TName;
END;
CLOSE tc384; DEALLOCATE tc384;
GO

/* ---------- C2. Delivery_CancelSession: gỡ gọi usp_FVN_FgLotCombine_ReleaseSession ---------- */
DECLARE @CDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_CancelSession',N'P'));
IF @CDef IS NOT NULL AND CHARINDEX(N'usp_FVN_FgLotCombine_ReleaseSession',@CDef)>0
BEGIN
    DECLARE @cs int=CHARINDEX(N'IF OBJECT_ID(N''MES.usp_FVN_FgLotCombine_ReleaseSession'',N''P'') IS NOT NULL',@CDef);
    IF @cs=0 THROW 66961,N'Lệch mốc đầu khối FgLotCombine_ReleaseSession trong Delivery_CancelSession.',1;
    DECLARE @ce int=CHARINDEX(N'EXEC MES.usp_FVN_FgLotCombine_ReleaseSession',@CDef,@cs);
    IF @ce=0 THROW 66962,N'Lệch mốc EXEC FgLotCombine_ReleaseSession trong Delivery_CancelSession.',1;
    SET @ce=CHARINDEX(N'END;',@CDef,@ce);
    IF @ce=0 THROW 66963,N'Lệch mốc END; khối FgLotCombine_ReleaseSession trong Delivery_CancelSession.',1;
    SET @CDef=STUFF(@CDef,@cs,(@ce+4)-@cs,N'');
    IF CHARINDEX(N'FgLotCombine',@CDef)>0 THROW 66964,N'Delivery_CancelSession vẫn còn tham chiếu FgLotCombine.',1;
    DECLARE @cu nvarchar(max)=UPPER(@CDef),@cp2 int=1,@cq2 int,@cf2 int=0;
    WHILE 1=1
    BEGIN
        SET @cp2=CHARINDEX(N'CREATE',@cu,@cp2);
        IF @cp2=0 BREAK;
        SET @cq2=@cp2+6;
        WHILE SUBSTRING(@cu,@cq2,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @cq2+=1;
        IF SUBSTRING(@cu,@cq2,4)=N'PROC' BEGIN SET @cf2=@cp2; BREAK; END;
        SET @cp2+=6;
    END;
    IF @cf2>0 SET @CDef=STUFF(@CDef,@cf2,6,N'ALTER');
    EXEC sys.sp_executesql @CDef;
END;
GO

/* ---------- C3. LabelPrint_Request: gỡ COMPONENT_LOT_COMBINE / FG_LOT_COMBINE / COMPONENT_PALLET ---------- */
DECLARE @LDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LabelPrint_Request',N'P'));
IF @LDef IS NOT NULL AND (CHARINDEX(N'FVN_ComponentLotCombine',@LDef)>0 OR CHARINDEX(N'FVN_FgLotCombine',@LDef)>0)
BEGIN
    IF CHARINDEX(N'''HU'',''PRODUCTION_ORDER_LABEL'',''FG_OUTPUT_PALLET'',''COMPONENT_LOT_COMBINE'',''FG_LOT_COMBINE''',@LDef)=0
        THROW 66965,N'Lệch mốc danh sách LabelSubjectType trong LabelPrint_Request.',1;
    SET @LDef=REPLACE(@LDef,
        N'''HU'',''PRODUCTION_ORDER_LABEL'',''FG_OUTPUT_PALLET'',''COMPONENT_LOT_COMBINE'',''FG_LOT_COMBINE''',
        N'''HU'',''PRODUCTION_ORDER_LABEL'',''FG_OUTPUT_PALLET''');
    DECLARE @ls int=CHARINDEX(N'ELSE IF @LabelSubjectType=''COMPONENT_PALLET''',@LDef),@le int;
    IF @ls>0
    BEGIN
        /* Dừng ngay trước nhánh PRODUCTION_ORDER_LABEL vì nhánh COMPONENT_PALLET kết thúc bằng END không có dấu ; */
        SET @le=CHARINDEX(N'ELSE IF @LabelSubjectType=''PRODUCTION_ORDER_LABEL''',@LDef,@ls);
        IF @le=0 THROW 66966,N'Lệch mốc nhánh kế tiếp PRODUCTION_ORDER_LABEL trong LabelPrint_Request.',1;
        SET @LDef=STUFF(@LDef,@ls,@le-@ls,N'');
    END;
    SET @ls=CHARINDEX(N'ELSE IF @LabelSubjectType=''COMPONENT_LOT_COMBINE''',@LDef);
    IF @ls=0 THROW 66967,N'Lệch mốc nhánh COMPONENT_LOT_COMBINE trong LabelPrint_Request.',1;
    SET @le=CHARINDEX(N'PrintQrPayload=@QrPayload) SET @Valid=1;',@LDef,@ls);
    IF @le=0 THROW 66968,N'Lệch mốc cuối nhánh FG_LOT_COMBINE trong LabelPrint_Request.',1;
    SET @le=CHARINDEX(N'END;',@LDef,@le);
    IF @le=0 THROW 66969,N'Lệch mốc END; nhánh FG_LOT_COMBINE trong LabelPrint_Request.',1;
    SET @LDef=STUFF(@LDef,@ls,(@le+4)-@ls,N';');
    IF CHARINDEX(N'FVN_ComponentLotCombine',@LDef)>0 OR CHARINDEX(N'FVN_FgLotCombine',@LDef)>0
        THROW 66970,N'LabelPrint_Request vẫn còn tham chiếu bảng combine sau khi cắt.',1;
    DECLARE @lu nvarchar(max)=UPPER(@LDef),@lp int=1,@lq int,@lf int=0;
    WHILE 1=1
    BEGIN
        SET @lp=CHARINDEX(N'CREATE',@lu,@lp);
        IF @lp=0 BREAK;
        SET @lq=@lp+6;
        WHILE SUBSTRING(@lu,@lq,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @lq+=1;
        IF SUBSTRING(@lu,@lq,4)=N'PROC' BEGIN SET @lf=@lp; BREAK; END;
        SET @lp+=6;
    END;
    IF @lf>0 SET @LDef=STUFF(@LDef,@lf,6,N'ALTER');
    EXEC sys.sp_executesql @LDef;
END;
GO

/* ---------- C4. Delivery_ScanAndAllocate: bỏ FVN-HU:/FVNFG|/FVN_FgLotCombine, bắt buộc FVN| v3 ---------- */
DECLARE @SDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
IF @SDef IS NOT NULL AND (CHARINDEX(N'FVN-HU:',@SDef)>0 OR CHARINDEX(N'FVNFG|',@SDef)>0 OR CHARINDEX(N'FVN_FgLotCombine',@SDef)>0)
BEGIN
    SET @SDef=REPLACE(@SDef,
        N'(LEFT(@QrPayload,7)=N''FVN-HU:'' OR LEFT(@QrPayload,6)=N''FVNFG|'')',
        N'LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2=N''FVN|''');
    DECLARE @ss int=CHARINDEX(N'SET @ContainerUid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));',@SDef),@se int;
    IF @ss=0 THROW 66971,N'Lệch mốc @ContainerUid trong Delivery_ScanAndAllocate.',1;
    SET @se=CHARINDEX(N'WHERE h352.QrPayload=@QrPayload;',@SDef,@ss);
    IF @se=0 THROW 66972,N'Lệch mốc h352.QrPayload trong Delivery_ScanAndAllocate.',1;
    SET @SDef=STUFF(@SDef,@ss,(@se+LEN(N'WHERE h352.QrPayload=@QrPayload;'))-@ss,
        N'SELECT @ContainerUid=h352.HandlingUnitUid FROM MES.FVN_HandlingUnit h352 WHERE h352.QrPayload=@QrPayload AND MES.ufn_FVN_QrV3Check(@QrPayload,h352.LabelId)=1;');
    SET @ss=CHARINDEX(N'IF @HandlingUnitId IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y2',@SDef);
    IF @ss>0
    BEGIN
        SET @se=CHARINDEX(N'THROW 61957,',@SDef,@ss);
        IF @se=0 THROW 66973,N'Lệch mốc THROW 61957 trong Delivery_ScanAndAllocate.',1;
        SET @se=CHARINDEX(N';',@SDef,@se);
        IF @se=0 THROW 66974,N'Lệch mốc kết thúc THROW 61957 trong Delivery_ScanAndAllocate.',1;
        SET @SDef=STUFF(@SDef,@ss,(@se+1)-@ss,N'');
    END;
    IF CHARINDEX(N'FVN-HU:',@SDef)>0 OR CHARINDEX(N'FVNFG|',@SDef)>0 OR CHARINDEX(N'FVN_FgLotCombine',@SDef)>0
        THROW 66975,N'Delivery_ScanAndAllocate vẫn còn tham chiếu FVN-HU:/FVNFG|/FVN_FgLotCombine.',1;
    DECLARE @su nvarchar(max)=UPPER(@SDef),@sp int=1,@sq int,@sf int=0;
    WHILE 1=1
    BEGIN
        SET @sp=CHARINDEX(N'CREATE',@su,@sp);
        IF @sp=0 BREAK;
        SET @sq=@sp+6;
        WHILE SUBSTRING(@su,@sq,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @sq+=1;
        IF SUBSTRING(@su,@sq,4)=N'PROC' BEGIN SET @sf=@sp; BREAK; END;
        SET @sp+=6;
    END;
    IF @sf>0 SET @SDef=STUFF(@SDef,@sf,6,N'ALTER');
    EXEC sys.sp_executesql @SDef;
END;
GO

/* ---------- C5. Delivery_ScanMultiLotHandlingUnit: bỏ FVN-HU:/FVNFG|, bắt buộc FVN| v3 ---------- */
DECLARE @MDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P'));
IF @MDef IS NOT NULL AND (CHARINDEX(N'FVN-HU:',@MDef)>0 OR CHARINDEX(N'FVNFG|',@MDef)>0)
BEGIN
    DECLARE @ms int=CHARINDEX(N'SET @Uid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));',@MDef),@me int;
    IF @ms=0 THROW 66976,N'Lệch mốc @Uid trong Delivery_ScanMultiLotHandlingUnit.',1;
    SET @me=CHARINDEX(N'THROW 58340,N''Handling unit QR format is invalid.'',1;',@MDef,@ms);
    IF @me=0 THROW 66977,N'Lệch mốc THROW 58340 trong Delivery_ScanMultiLotHandlingUnit.',1;
    SET @MDef=STUFF(@MDef,@ms,(@me+LEN(N'THROW 58340,N''Handling unit QR format is invalid.'',1;'))-@ms,
        N'IF LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2<>N''FVN|'' THROW 58340,N''Handling unit QR format is invalid (expected FVN v3).'',1; SELECT @Uid=h352.HandlingUnitUid FROM MES.FVN_HandlingUnit h352 WHERE h352.QrPayload=@QrPayload AND MES.ufn_FVN_QrV3Check(@QrPayload,h352.LabelId)=1; IF @Uid IS NULL THROW 58340,N''Handling unit QR is invalid or not registered as FVN v3.'',1;');
    IF CHARINDEX(N'FVN-HU:',@MDef)>0 OR CHARINDEX(N'FVNFG|',@MDef)>0
        THROW 66978,N'Delivery_ScanMultiLotHandlingUnit vẫn còn FVN-HU: hoặc FVNFG|.',1;
    DECLARE @mu nvarchar(max)=UPPER(@MDef),@mp int=1,@mq int,@mf int=0;
    WHILE 1=1
    BEGIN
        SET @mp=CHARINDEX(N'CREATE',@mu,@mp);
        IF @mp=0 BREAK;
        SET @mq=@mp+6;
        WHILE SUBSTRING(@mu,@mq,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @mq+=1;
        IF SUBSTRING(@mu,@mq,4)=N'PROC' BEGIN SET @mf=@mp; BREAK; END;
        SET @mp+=6;
    END;
    IF @mf>0 SET @MDef=STUFF(@MDef,@mf,6,N'ALTER');
    EXEC sys.sp_executesql @MDef;
END;
GO

/* ---------- Quyền cơ bản ---------- */
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_PackagingSpec_Resolve TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HandlingUnit_Pack TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_HandlingUnit_Unpack TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_Label_ResolveV1 TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_Label_History TO MES_Operator;
END;
GO

/* ---------- Ghi ledger & kiểm tra chỉ đọc sau triển khai ---------- */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('384',N'FVN label config alignment (PackagingSpec, HU Uom/PackageSpec snapshot, Pallet-Carton relation, ResolveV1/History) + fixes 296/382/383');
GO

SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384';

/* Module còn literal QR cũ (chỉ đọc; đối chiếu trên DB thật). */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleWithLegacyLiteral,o.type_desc,
       CASE WHEN m.definition LIKE N'%FVN-HU:%' THEN 1 ELSE 0 END AS HasFvnHu,
       CASE WHEN m.definition LIKE N'%FVNFG|%' THEN 1 ELSE 0 END AS HasFvnFg,
       CASE WHEN m.definition LIKE N'%FVN1|%' THEN 1 ELSE 0 END AS HasFvn1,
       CASE WHEN m.definition LIKE N'%FVN2|%' THEN 1 ELSE 0 END AS HasFvn2,
       CASE WHEN m.definition LIKE N'%FVNWIP|%' THEN 1 ELSE 0 END AS HasFvnWip
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE o.is_ms_shipped=0
  AND o.name NOT IN(N'usp_FVN_QrCutover_Readiness',N'usp_FVN_QrCutover_SetEnforcement',N'ufn_FVN_QrV3Check',N'tr_FVN_HandlingUnit_QrV3Only')
  AND (m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVNFG|%' OR m.definition LIKE N'%FVN1|%'
       OR m.definition LIKE N'%FVN2|%' OR m.definition LIKE N'%FVNWIP|%')
ORDER BY ModuleWithLegacyLiteral;

/* Quy cách linh kiện cũ chưa có bản ghi tương ứng trong MES.FVN_PackagingSpec (chỉ đọc, để rà soát chuyển đổi). */
SELECT COUNT(*) AS ComponentPackSpecRowsWithoutV3Spec
FROM MES.FVN_ComponentPackSpec c
WHERE c.IsActive=1
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_PackagingSpec p
                 WHERE p.SiteCode=c.SiteCode AND p.PartNo=c.PartNo AND p.LabelCategory='COMPONENT'
                   AND p.SupplierCode=c.SupplierCode AND p.IsActive=1);
GO
