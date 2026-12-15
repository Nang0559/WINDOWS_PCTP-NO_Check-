/*
 Migration 256: customer destination routing fails closed, Site-wide customer rules, VN2W default FG
 location, and the data needed by the factory pallet voucher / carton label.
 - A selected customer only resolves to a rule of that customer (Part rule first, then all-Part rule).
   It never falls back to the general Part rule or the Site default.
 - Without a customer: general Part rule, then Site default.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER. Apply after 255. Rollback: Rollback/256_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58750,N'Migration 256 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='255')
    THROW 58751,N'Cần chạy migration 255 trước migration 256.',1;
GO
IF OBJECT_ID(N'MES.fn_FVN_ProductionOutput_Destination',N'IF') IS NOT NULL
    DROP FUNCTION MES.fn_FVN_ProductionOutput_Destination;
GO
CREATE FUNCTION MES.fn_FVN_ProductionOutput_Destination
(@Site nvarchar(30),@Part nvarchar(100),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100))
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) WITH TIES r.RuleId,r.SiteCode,r.PartNo,r.CustomerNo,r.CatalogNo,
           r.DestinationSlotId,r.QtyPerCarton,r.QtyPerPallet,p.RuleScope
    FROM MES.FVN_ProductionOutputDestinationRule r
    CROSS APPLY(SELECT CASE WHEN r.CustomerNo IS NOT NULL AND r.PartNo IS NOT NULL THEN 1
                                  WHEN r.CustomerNo IS NOT NULL THEN 2
                                  WHEN r.PartNo IS NOT NULL THEN 3
                                  ELSE 4 END AS RuleScope) p
    WHERE r.SiteCode=@Site AND (r.PartNo=@Part OR r.PartNo IS NULL)
      AND (r.CustomerNo=@CustomerNo OR (r.CustomerNo IS NULL AND @CustomerNo IS NULL))
      AND (r.CatalogNo IS NULL OR r.CatalogNo=@CatalogNo)
      AND r.IsActive=1 AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
      AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME()))
    ORDER BY p.RuleScope
);
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputDestinationRule_Save
    @RuleId bigint=NULL,
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @CustomerNo nvarchar(30)=NULL,
    @CatalogNo nvarchar(100)=NULL,
    @DestinationSlotId int,
    @QtyPerCarton int=NULL,
    @QtyPerPallet int=NULL,
    @EffectiveFrom date,
    @EffectiveTo date=NULL,
    @IsActive bit=1,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @CatalogNo=NULLIF(LTRIM(RTRIM(ISNULL(@CatalogNo,N''))),N'');
    IF @SiteCode=N'' OR (@PartNo IS NULL AND @CatalogNo IS NOT NULL) OR @DestinationSlotId<=0
       OR NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'') IS NULL
        THROW 58274, 'Site, destination slot and actor are required; a CatalogNo rule also requires Part.', 1;
    IF @CustomerNo IS NULL AND @CatalogNo IS NOT NULL
        THROW 58275, 'CatalogNo cannot be configured without CustomerNo.', 1;
    IF @EffectiveFrom IS NULL OR (@EffectiveTo IS NOT NULL AND @EffectiveTo<@EffectiveFrom)
        THROW 58275, 'Destination rule effective dates are invalid.', 1;
    IF (@QtyPerCarton IS NOT NULL AND @QtyPerCarton NOT BETWEEN 1 AND 9999)
       OR (@QtyPerPallet IS NOT NULL AND @QtyPerPallet NOT BETWEEN 1 AND 9999)
        THROW 58276, 'Pack quantities must be between 1 and 9999.', 1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 58277, 'Site is inactive or unknown.', 1;
    IF @PartNo IS NOT NULL AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 58278, 'Inventory Part is not present in synchronized IFS master.', 1;
    IF @CustomerNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo)
        THROW 58279, 'Customer is not present in synchronized IFS customer master.', 1;
    IF @CatalogNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM IFS.FVN_SalesPart s
        JOIN IFS.FVN_SalesPartCrossReference x ON x.SiteCode=s.SiteCode AND x.CatalogNo=s.CatalogNo
        WHERE s.SiteCode=@SiteCode AND s.InventoryPartNo=@PartNo AND s.CatalogNo=@CatalogNo
          AND s.IsPresentInIfs=1 AND x.IsPresentInIfs=1
          AND (@CustomerNo IS NULL OR x.CustomerNo=@CustomerNo))
        THROW 58279, 'CatalogNo does not resolve to the selected Site/Part/Customer in IFS.', 1;
    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@DestinationSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG')
        THROW 58279, 'Destination slot must be an active FG slot in the selected Site.', 1;
    IF @PartNo IS NOT NULL AND (COALESCE(@QtyPerCarton,(SELECT QtyPerCarton FROM MES.FVN_ProductionPackSpec
                               WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL
       OR COALESCE(@QtyPerPallet,(SELECT QtyPerPallet FROM MES.FVN_ProductionPackSpec
                                  WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL)
        THROW 58279, 'Pack spec is required either on the rule or on the Site/Part master.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r WITH (UPDLOCK,HOLDLOCK)
            WHERE r.SiteCode=@SiteCode AND ISNULL(r.PartNo,N'')=ISNULL(@PartNo,N'') AND r.RuleId<>ISNULL(@RuleId,0)
              AND ((r.CustomerNo=@CustomerNo) OR (r.CustomerNo IS NULL AND @CustomerNo IS NULL))
              AND (r.CatalogNo IS NULL OR @CatalogNo IS NULL OR r.CatalogNo=@CatalogNo)
              AND r.IsActive=1 AND @IsActive=1
              AND @EffectiveFrom<=ISNULL(r.EffectiveTo,CONVERT(date,'99991231',112))
              AND ISNULL(@EffectiveTo,CONVERT(date,'99991231',112))>=r.EffectiveFrom
        )
            THROW 58279, 'An overlapping active destination rule already exists; mapping must resolve uniquely.', 1;

        IF @RuleId IS NULL
        BEGIN
            INSERT MES.FVN_ProductionOutputDestinationRule
                (SiteCode,PartNo,CustomerNo,CatalogNo,DestinationSlotId,QtyPerCarton,QtyPerPallet,
                 EffectiveFrom,EffectiveTo,IsActive,CreatedBy)
            VALUES
                (@SiteCode,@PartNo,@CustomerNo,@CatalogNo,@DestinationSlotId,@QtyPerCarton,@QtyPerPallet,
                 @EffectiveFrom,@EffectiveTo,@IsActive,@ActorCode);
            SET @RuleId=SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE MES.FVN_ProductionOutputDestinationRule
               SET SiteCode=@SiteCode,PartNo=@PartNo,CustomerNo=@CustomerNo,CatalogNo=@CatalogNo,
                   DestinationSlotId=@DestinationSlotId,QtyPerCarton=@QtyPerCarton,QtyPerPallet=@QtyPerPallet,
                   EffectiveFrom=@EffectiveFrom,EffectiveTo=@EffectiveTo,IsActive=@IsActive,
                   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
             WHERE RuleId=@RuleId;
            IF @@ROWCOUNT=0 THROW 58279, 'Destination rule not found.', 1;
        END;
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_ProductionOutputDestinationRule WHERE RuleId=@RuleId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
/* VN2W stores finished goods at 40-FG-DOMESTIC. Seed it as the editable Site default only when the Site has
   no default row yet and the Location is exactly one active FG slot. */
INSERT MES.FVN_ProductionOutputDestinationRule(SiteCode,PartNo,CustomerNo,DestinationSlotId,CreatedBy)
SELECT sm.SiteCode,NULL,NULL,MIN(sm.SlotId),N'MIGRATION-256'
FROM dbo.FVN_SlotMesLocation sm
JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
WHERE sm.SiteCode=N'VN2W' AND sm.LocationNo=N'40-FG-DOMESTIC' AND sm.IsPrimary=1 AND sm.IsActive=1
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r
                 WHERE r.SiteCode=sm.SiteCode AND r.PartNo IS NULL AND r.CustomerNo IS NULL)
GROUP BY sm.SiteCode HAVING COUNT(*)=1;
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
       hc.InternalLotNo,hc.ProductionLotCode,
       o.ProductionDate,o.ShiftCode,ip.Description AS PartDescription
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
JOIN MES.FVN_HandlingUnitContent hc ON hc.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=dl.DistributionId
JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=d.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId
OUTER APPLY (SELECT TOP (1) x.Description FROM IFS.FVN_InventoryPart x
             WHERE x.SiteCode=v.SiteCode AND x.PartNo=v.PartNo) ip
LEFT JOIN IFS.FVN_Customer c ON c.CustomerNo=v.CustomerNo
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=v.SiteCode AND sm.SlotId=v.DestinationSlotId AND sm.IsPrimary=1;
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_VoucherCartons
    @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @VoucherId bigint;
    SELECT @VoucherId=v.VoucherId FROM MES.FVN_ProductionOutputPalletVoucher v
    WHERE v.SiteCode=@SiteCode AND v.PackageStatus<>'CANCELLED'
      AND (v.QrPayload=@QrPayload OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet p
           WHERE p.VoucherId=v.VoucherId AND p.QrPayload=@QrPayload));
    IF @VoucherId IS NULL THROW 58611,N'Không tìm thấy phiếu của QR này trong Site.',1;
    SELECT p.PalletNo AS [Pallet],c.CartonNo AS [Thùng],h.ContainerCode AS [Mã thùng],
           c.PlannedQty AS [Số lượng],c.ReceivedQty AS [Đã nhận],c.PlannedQty-c.ReceivedQty AS [Còn thiếu],
           v.VoucherNo AS [Phiếu],
           CASE WHEN v.CustomerNo IS NULL THEN N'Kho chung'
                ELSE v.CustomerNo+ISNULL(N' - '+cu.CustomerName,N'') END AS [Khách hàng],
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
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='256')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('256',N'Production output: customer routing fails closed, Site customer rules, VN2W default, print fields');
GO
/* Kiểm tra sau khi chạy 1: Site đang hoạt động chưa có kho thành phẩm mặc định (cấu hình trong ứng dụng). */
SELECT s.SiteCode AS SiteChuaCoKhoMacDinh FROM dbo.FVN_PCTPSite s
WHERE s.IsActive=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r
      WHERE r.SiteCode=s.SiteCode AND r.PartNo IS NULL AND r.CustomerNo IS NULL AND r.IsActive=1);
/* Kiểm tra sau khi chạy 2: dòng có khách hàng đã lưu theo rule không phải của khách (lỗi cũ), còn chờ nhận. */
SELECT d.SiteCode,d.PartNo,d.OperationExecutionId,l.DistributionLineId,l.CustomerNo,l.DestinationSlotId,
       l.Qty,l.ReceivedQty
FROM MES.FVN_ProductionOutputDistribution d
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
JOIN MES.FVN_ProductionOutputDestinationRule r ON r.RuleId=l.DestinationRuleId
WHERE d.Status='RECORDED' AND l.CustomerNo IS NOT NULL AND r.CustomerNo IS NULL AND l.ReceivedQty<l.Qty;
GO
