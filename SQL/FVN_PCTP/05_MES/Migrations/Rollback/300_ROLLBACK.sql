/* Rollback 300 is permitted only before Phase 1 APIs or lifecycle integrations have written business data.
   The read-only legacy-evidence and WIP projection views are intentionally retained because they are compatible
   with migration 192/298 and preserve NG_RETURN / REPLACEMENT_ISSUE visibility. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60095,N'Chỉ rollback trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
   AND OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60096,N'Migration 300 chưa được ghi nhận và cũng không có đối tượng để rollback.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60097,N'Thiếu bảng Phase1Control; cần kiểm tra migration 300 đã chạy một phần.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE PhaseStatus='ACTIVE')
    THROW 60098,N'Phase 1 đã ACTIVE; không rollback, chỉ được migration tiến về phía trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey LIKE N'M300-%')
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE AddedBy IS NOT NULL)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation o
            CROSS JOIN MES.FVN_HandlingUnitPhase1Control c
            WHERE o.CreatedAtUtc>=c.UpdatedAtUtc)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey LIKE N'M300-HU-ORIGINAL-%')
    THROW 60099,N'Migration 300 đã phát sinh chứng từ/tem/lifecycle event; không rollback để tránh mất dấu vết.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnit_LifecycleBaseline;

    EXEC(N'ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit
    @ComponentLotId bigint,@Quantity decimal(19,6),@Actor nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 59890,N''Helper phải chạy trong transaction nhận linh kiện.'',1;
    IF @ComponentLotId IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@Actor)),N'''') IS NULL
        THROW 59891,N''ComponentLot, số lượng dương và Actor là bắt buộc.'',1;
    DECLARE @Site nvarchar(30),@Part nvarchar(100),@LotNo nvarchar(120),@TemNo int,
            @Qr nvarchar(500),@MaterialLotId bigint,@InternalLot nvarchar(120),
            @HuId bigint,@HuSite nvarchar(30),@HuStatus varchar(16),@Lock int;
    SELECT @Site=c.SiteCode,@Part=c.PartNo,@LotNo=c.LotNo,@TemNo=c.TemNo,@Qr=c.QrPayload,
           @MaterialLotId=c.MaterialLotId,@InternalLot=ml.LotNo
    FROM MES.FVN_ComponentLot c
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE c.ComponentLotId=@ComponentLotId;
    IF @Site IS NULL THROW 59892,N''Không tìm thấy component tem.'',1;
    IF @MaterialLotId IS NULL OR @InternalLot IS NULL THROW 59893,N''Component tem chưa liên kết MaterialLot.'',1;
    IF LEN(@Qr)>120 THROW 59894,N''QR tem vượt giới hạn QR của HU.'',1;
    DECLARE @Resource nvarchar(255)=N''FVN_TemHandlingUnit:''+@Qr;
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
    IF @Lock<0 THROW 59895,N''Không khóa được component tem.'',1;
    SELECT @HuId=HandlingUnitId,@HuSite=SiteCode,@HuStatus=HandlingUnitStatus
    FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;
    IF @HuId IS NULL
    BEGIN
        DECLARE @Code nvarchar(80)=LEFT(N''TEM-''+@LotNo+N''-''+CONVERT(nvarchar(10),@TemNo),80);
        INSERT MES.FVN_HandlingUnit
            (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Site,@Code,@Qr,''BOX'',''SEALED'',@Actor,@Actor,SYSUTCDATETIME());
        SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HuId,@MaterialLotId,@Part,@InternalLot,NULL,@Quantity,@Actor);
    END
    ELSE
    BEGIN
        IF @HuSite<>@Site OR @HuStatus<>''SEALED''
            THROW 59896,N''HU tem hiện hữu không thuộc Site hoặc không ở trạng thái SEALED.'',1;
        UPDATE MES.FVN_HandlingUnitContent
           SET PackedQty=PackedQty+@Quantity,AddedBy=@Actor,AddedAtUtc=SYSUTCDATETIME()
        WHERE HandlingUnitId=@HuId AND MaterialLotId=@MaterialLotId AND PartNo=@Part;
        IF @@ROWCOUNT<>1 THROW 59897,N''HU tem hiện hữu chứa PartNo/LOT khác với component tem.'',1;
    END;
END;');
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create;

    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitPhase1Readiness;
    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation;

    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK';
    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='NONE' AND ToState='LEGACY_UNCLASSIFIED' AND EventType='STATUS_CORRECTED';

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperationLine DROP COLUMN AddedBy;

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledBy;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledAtUtc') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledAtUtc;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelReason') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelReason;

    DROP TABLE MES.FVN_HandlingUnitPhase1Control;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='300';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO
