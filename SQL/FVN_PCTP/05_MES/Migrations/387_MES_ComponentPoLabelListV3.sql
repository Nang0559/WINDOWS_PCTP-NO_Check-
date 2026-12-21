/* 387 - Tạo MES.usp_FVN_ComponentPO_LabelList (chuẩn FVN v3, khớp PCTP/Modules/KhoLinhKien/ComponentPoLabelPrint.cs).
   Khắc phục lỗi UI Tab 4 ("4. Phát hành tem"): Could not find stored procedure 'MES.usp_FVN_ComponentPO_LabelList'.
   - Chỉ trả về tem PO đã phát hành theo chuẩn v3 (LabelId IS NOT NULL, HandlingUnitId IS NOT NULL, Status IN ('ISSUED','PARTIALLY_RECEIVED')).
   - Tem legacy cũ (FVN|lot|STT không có LabelId) KHÔNG được trả về để in lại dưới dạng v3 (UNIFIED_LABEL_STANDARD §14 bước 7).
   - Khi @OnlyUnprinted = 1: loại các HU đã có lượt in mới nhất PrintStatus = 'PRINTED'.
   SQL Server 2016 SP1. Yêu cầu 381. Rollback: Rollback/387_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67100,N'Migration 387 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381')
    THROW 67101,N'Cần migration 381 (ComponentLot.LabelId / HandlingUnitId) trước 387.',1;
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'LabelId') IS NULL OR COL_LENGTH(N'MES.FVN_ComponentLot',N'HandlingUnitId') IS NULL
    THROW 67102,N'Thiếu cột LabelId hoặc HandlingUnitId trên MES.FVN_ComponentLot.',1;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelList',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_LabelList AS RETURN 0;');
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
           lp.PrintedAtUtc
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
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

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_LabelList TO MES_Operator;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='387')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('387',N'Add MES.usp_FVN_ComponentPO_LabelList (FVN v3 HU labels only)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='387';
GO
