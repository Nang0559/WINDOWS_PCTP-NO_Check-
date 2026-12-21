/* 388 - Tem HU linh kiện v3 có đủ thông tin như tem cũ: Maker (mã + tên nhà cung cấp) và ngày phát hành LOT.
   MES.usp_FVN_ComponentPO_LabelList (387) thiếu SupplierCode / SupplierName / LotIssueDate nên mẫu COMPONENT_CARTON in "Maker:" và "Date:" trống
   (ComponentPoLabelData / ComponentCartonLabelReport đã đọc các cột này). Thêm 3 cột CUỐI danh sách; cột cũ giữ nguyên tên và thứ tự.
   - SupplierName: ưu tiên tên chụp trên PO (SupplierNameSnapshot), rỗng thì lấy IFS.FVN_Supplier, không có thì chuỗi rỗng.
   Yêu cầu 387. Rollback: Rollback/388_ROLLBACK.sql. SQL Server 2016 SP1. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67200,N'Migration 388 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='387')
    THROW 67201,N'Cần migration 387 trước 388.',1;
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'SupplierCode') IS NULL OR COL_LENGTH(N'MES.FVN_ComponentLot',N'LotIssueDate') IS NULL
    THROW 67202,N'Thiếu cột SupplierCode hoặc LotIssueDate trên MES.FVN_ComponentLot.',1;
IF OBJECT_ID(N'IFS.FVN_Supplier',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentPurchaseOrder',N'U') IS NULL
    THROW 67203,N'Thiếu IFS.FVN_Supplier hoặc MES.FVN_ComponentPurchaseOrder.',1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelList
    @PurchaseOrderId bigint,
    @OnlyUnprinted bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0
        THROW 67110,N'PurchaseOrderId là bắt buộc.',1;

    SET @OnlyUnprinted=ISNULL(@OnlyUnprinted,0);

    SELECT c.ComponentLotId,
           c.PurchaseOrderLineId,
           l.[LineNo],
           c.HandlingUnitId,
           h.ContainerCode,
           c.LabelId,
           c.PartNo,
           COALESCE(NULLIF(LTRIM(RTRIM(l.PartDescription)),N''),ip.Description) AS PartDescription,
           ISNULL(NULLIF(LTRIM(RTRIM(l.UnitCode)),N''),N'PCS') AS UnitCode,
           c.LotNo,
           c.TemNo,
           c.IssuedQty,
           c.ReceivedQty,
           h.QrPayload,
           c.Status AS LotStatus,
           lc.LifecycleState,
           COALESCE(lp.PrintStatus,'NOT_PRINTED') AS PrintStatus,
           lp.PrintedAtUtc,
           c.SupplierCode,
           COALESCE(NULLIF(LTRIM(RTRIM(po.SupplierNameSnapshot)),N''),NULLIF(LTRIM(RTRIM(sp.SupplierName)),N''),N'') AS SupplierName,
           c.LotIssueDate
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
    LEFT JOIN IFS.FVN_Supplier sp ON sp.SupplierCode=c.SupplierCode
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
    LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.SiteCode AND ip.PartNo=c.PartNo
    OUTER APPLY
    (
        SELECT TOP(1) p.PrintStatus,p.PrintedAtUtc
        FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=h.HandlingUnitId
        ORDER BY p.LabelPrintId DESC
    ) lp
    WHERE l.PurchaseOrderId=@PurchaseOrderId
      AND c.LabelId IS NOT NULL
      AND c.HandlingUnitId IS NOT NULL
      AND c.Status IN('ISSUED','PARTIALLY_RECEIVED')
      AND ISNULL(lc.LifecycleState,'') NOT IN('VOID','RETIRED','SHIPPED','CONSUMED')
      AND (@OnlyUnprinted=0 OR ISNULL(lp.PrintStatus,'')<>'PRINTED')
    ORDER BY l.[LineNo],c.ComponentLotId;
END;
GO
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_LabelList TO MES_Operator;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='388')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('388',N'ComponentPO LabelList: add Maker (SupplierCode/SupplierName) and LotIssueDate');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='388';
GO
