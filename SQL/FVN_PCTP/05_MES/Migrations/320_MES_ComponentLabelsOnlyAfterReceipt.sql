/*
 Migration 320: prevent component PO labels from creating physical handling units before receipt.
 Prerequisites: 063 (component pallet workflow), 295 (component HU label identity),
                303 (receipt-time HU allocation and label request).
 SQL Server 2016 compatible. Forward-only safety guard; no data is deleted or rewritten.

 New operational rule:
 - PO upload/release is not a physical receipt.
 - A physical component HU/box label is created by the receipt workflow (303).
 - Reprint uses the existing HU QR through the HU label reprint workflow.
 - The legacy PO-level carton/pallet label builders are blocked.
 - Existing PO/LOT/pallet/history rows remain untouched for audit and historical receipt lookup.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 61800,N'Migration 320 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 61801,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303')
    THROW 61802,N'Cần migrations 063, 295 và 303 trước migration 320.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletBuild',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
    THROW 61803,N'Thiếu đối tượng nền cho guard tem thùng linh kiện.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='320')
    THROW 61804,N'Migration 320 đã được ghi nhận; không chạy lại.',1;
GO

/* Keep the existing signature for callers, but never create a HU from a PO LOT at print time. */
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
        THROW 61810,N'QR và người thao tác là bắt buộc.',1;

    DECLARE @HuId bigint,@HuSite nvarchar(30),@LotId bigint,@LotSite nvarchar(30),
            @LotStatus varchar(20),@Lifecycle varchar(24);

    SELECT @LotId=c.ComponentLotId,@LotSite=c.SiteCode,@LotStatus=c.Status
    FROM MES.FVN_ComponentLot c
    WHERE c.QrPayload=@QrPayload;

    IF @LotId IS NOT NULL AND @LotStatus='CANCELLED'
        THROW 61811,N'Tem LOT đã hủy; không được in hoặc in lại.',1;

    SELECT @HuId=h.HandlingUnitId,@HuSite=h.SiteCode
    FROM MES.FVN_HandlingUnit h
    WHERE h.QrPayload=@QrPayload;

    IF @HuId IS NULL
    BEGIN
        IF @LotId IS NOT NULL
            THROW 61812,N'LOT PO chưa được nhận thực tế. Mã thùng chỉ được tạo tại bước xác nhận nhận hàng; không tạo HU khi in tem.',1;
        THROW 61813,N'QR chưa được đăng ký thành mã thùng (HU). Không tự tạo danh tính khi in tem.',1;
    END;

    IF @LotId IS NOT NULL AND @HuSite<>@LotSite
        THROW 61814,N'QR HU thuộc Site khác với LOT PO.',1;

    IF @LotId IS NOT NULL
    BEGIN
        SELECT @Lifecycle=l.LifecycleState
        FROM MES.FVN_HandlingUnitLifecycle l
        WHERE l.HandlingUnitId=@HuId;

        IF @Lifecycle IS NULL OR @Lifecycle='AWAITING_RECEIPT'
            THROW 61815,N'Không có bằng chứng vòng đời HU đã vào kho; không được in tem thùng trước khi xác nhận nhận hàng thực tế.',1;
    END;

    SELECT @HuId AS HandlingUnitId,@HuSite AS SiteCode,@QrPayload AS QrPayload;
END;
GO

/* The old pallet builder grouped PO-issued LOTs before physical receipt. Keep its API but fail closed. */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletBuild
    @PurchaseOrderId bigint,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0
        THROW 61820,N'PurchaseOrderId không hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 61821,N'ActorCode là bắt buộc.',1;

    THROW 61822,N'Đã khóa tạo/in tem pallet từ PO trước khi nhận hàng. Hãy xác nhận nhận hàng, tạo HU thực nhận và quản lý tem theo QR HU.',1;
END;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('320',N'Block pre-receipt component PO carton/pallet label identity; receipt-owned HU labels');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='320';
GO
