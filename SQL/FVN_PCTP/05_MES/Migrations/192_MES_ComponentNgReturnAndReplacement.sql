/*
 Migration 192: tra linh kien NG ve PART (quarantine) + yeu cau giao bu RIENG, tach khoi net nhu cau.

 Boi canh: "Quy trinh xu ly hang loi" (PhieuXuLyBatThuong / QTChungStatus) duoc dung lam khung; ton kho va giao bu cua
 linh kien KHONG di qua SlotLot/StockTP/GiaoBuNGService ma di qua MES canonical (FVN_InventoryBalance + InventoryTransaction).

 Ba huong:
  1. Giao bu = ComponentRequest rieng (RequestType='REPLACEMENT', gan NgReturnId, khong gan dong nhu cau).
     - Khong dinh vao FIFO trigger tr_FVN_ComponentIssueLine_AllocateRequest (khop theo ComponentDemandLineId, ma dong giao bu NULL).
     - Phan WIP da cap cho giao bu bi TRU khoi surplus trong MES.fn_FVN_ComponentDemandNet, nen khong lam giam nhu cau BUY binh thuong.
     - Khong cong vao FVN_ComponentDemandLine.IssuedQty.
  2. NG phat hien SAU KHI da tieu hao vao san pham: KHONG tra ve PART. Ghi dong CONSUMED_TRACED (scrap co truy vet genealogy:
     HandlingUnitMaterialEvent CONSUME_FROM_WIP -> MaterialExecutionEventId -> ProductionLotId). Khong co movement ton kho.
  3. Tiep nhan NG ve PART/quarantine: movement QUARANTINE (WIP -> PART, state QUARANTINE), xu ly tiep RETURN_SUPPLIER / SCRAP / RELEASE.
     Quyen rieng MES.COMPONENT_NG_RECEIVE (xem 08_Security/088_MES_ComponentNgReceivePermission.sql).

 Sua doi doi tuong hien co (da kiem tra, chua chay tren SQL Server):
  - MES.FVN_ComponentRequest / Line: them cot, cho phep NULL demand id / demand line id.
  - MES.FVN_HandlingUnitMaterialEvent: them event NG_RETURN, REPLACEMENT_ISSUE (CHECK moi) + 2 cot tham chieu.
  - MES.vw_FVN_HandlingUnitWipBalance: REPLACEMENT_ISSUE cong vao IssuedToWipQty, NG_RETURN tru khoi WipRemainingQty.
  - MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit: ALTER tu OBJECT_DEFINITION de REPLACEMENT_ISSUE duoc tinh nhu hang da cap vao WIP.
  - MES.fn_FVN_ComponentDemandNet, usp_FVN_ComponentRequest_List/Lines/ByPlanLine.
 Khong dual-write SlotLot/StockTP. SQL Server 2016 compatible. Ap dung sau 191. Rollback: Rollback/192_ROLLBACK.sql (chua viet).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59800, 'Migration 192 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '191')
    THROW 59801, 'Migration 191 must be applied before 192.', 1;
IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandNet', N'IF') IS NULL OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NULL
    THROW 59802, 'Migrations 184/186 objects are missing.', 1;
IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement', N'P') IS NULL
    THROW 59803, 'dbo.usp_FVN_PCTP_PostStockMovement (migration 025) is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192')
    THROW 59804, 'Migration 192 was already applied.', 1;
GO

/* ===================== 1. ComponentRequest: loai NORMAL / REPLACEMENT ===================== */
IF COL_LENGTH(N'MES.FVN_ComponentRequest', N'RequestType') IS NULL
    ALTER TABLE MES.FVN_ComponentRequest
        ADD RequestType varchar(12) NOT NULL CONSTRAINT DF_FVN_ComponentRequest_Type DEFAULT('NORMAL');
IF COL_LENGTH(N'MES.FVN_ComponentRequest', N'NgReturnId') IS NULL
    ALTER TABLE MES.FVN_ComponentRequest ADD NgReturnId bigint NULL;
IF COL_LENGTH(N'MES.FVN_ComponentRequest', N'ReplacementConsumedAtUtc') IS NULL
    ALTER TABLE MES.FVN_ComponentRequest ADD ReplacementConsumedAtUtc datetime2(3) NULL;
GO
/* Doi cot sang NULL: phai go FK/index phu thuoc roi tao lai (SQL Server tu choi ALTER COLUMN khi cot nam trong index/FK). */
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentRequest_Demand') ALTER TABLE MES.FVN_ComponentRequest DROP CONSTRAINT FK_FVN_ComponentRequest_Demand;
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentRequest_PlanLine') ALTER TABLE MES.FVN_ComponentRequest DROP CONSTRAINT FK_FVN_ComponentRequest_PlanLine;
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentRequestLine_Demand') ALTER TABLE MES.FVN_ComponentRequestLine DROP CONSTRAINT FK_FVN_ComponentRequestLine_Demand;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentRequestLine_Demand' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequestLine')) DROP INDEX IX_FVN_ComponentRequestLine_Demand ON MES.FVN_ComponentRequestLine;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentRequest_SiteStatus' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequest')) DROP INDEX IX_FVN_ComponentRequest_SiteStatus ON MES.FVN_ComponentRequest;
GO
ALTER TABLE MES.FVN_ComponentRequest ALTER COLUMN ComponentDemandId bigint NULL;
ALTER TABLE MES.FVN_ComponentRequest ALTER COLUMN ProductionPlanLineId bigint NULL;
ALTER TABLE MES.FVN_ComponentRequestLine ALTER COLUMN ComponentDemandLineId bigint NULL;
GO
ALTER TABLE MES.FVN_ComponentRequest ADD CONSTRAINT FK_FVN_ComponentRequest_Demand FOREIGN KEY (ComponentDemandId) REFERENCES MES.FVN_ComponentDemandHeader(ComponentDemandId);
ALTER TABLE MES.FVN_ComponentRequest ADD CONSTRAINT FK_FVN_ComponentRequest_PlanLine FOREIGN KEY (ProductionPlanLineId) REFERENCES MES.FVN_ProductionPlanLine(ProductionPlanLineId);
ALTER TABLE MES.FVN_ComponentRequestLine ADD CONSTRAINT FK_FVN_ComponentRequestLine_Demand FOREIGN KEY (ComponentDemandLineId) REFERENCES MES.FVN_ComponentDemandLine(ComponentDemandLineId);
CREATE INDEX IX_FVN_ComponentRequestLine_Demand ON MES.FVN_ComponentRequestLine (ComponentDemandLineId) INCLUDE (ComponentRequestId, RequestedQty, IssuedQty);
CREATE INDEX IX_FVN_ComponentRequest_SiteStatus ON MES.FVN_ComponentRequest (SiteCode, Status) INCLUDE (ProductionPlanLineId, RequestedAtUtc);
GO

/* ===================== 2. Phieu tra NG linh kien ===================== */
IF OBJECT_ID(N'MES.FVN_ComponentNgReturn', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentNgReturn
(
    NgReturnId           bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentNgReturn PRIMARY KEY,
    NgReturnNo           nvarchar(40)  NOT NULL,
    SiteCode             nvarchar(30)  NOT NULL,
    DefectTicketNo       nvarchar(60)  NOT NULL,   /* ma PhieuXuLyBatThuong (khung quy trinh chung) */
    ProductionPlanLineId bigint        NULL,
    Status               varchar(16)   NOT NULL CONSTRAINT DF_FVN_ComponentNgReturn_Status DEFAULT('OPEN'),
    Reason               nvarchar(400) NULL,
    CreatedBy            nvarchar(100) NOT NULL,
    CreatedAtUtc         datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ComponentNgReturn_At DEFAULT(SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_ComponentNgReturn_No UNIQUE (SiteCode, NgReturnNo),
    CONSTRAINT FK_FVN_ComponentNgReturn_PlanLine FOREIGN KEY (ProductionPlanLineId) REFERENCES MES.FVN_ProductionPlanLine(ProductionPlanLineId),
    CONSTRAINT CK_FVN_ComponentNgReturn_Status CHECK (Status IN ('OPEN','QUARANTINED','DISPOSED','CANCELLED'))
);
GO
IF OBJECT_ID(N'MES.FVN_ComponentNgReturnLine', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentNgReturnLine
(
    NgReturnLineId             bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentNgReturnLine PRIMARY KEY,
    NgReturnId                 bigint        NOT NULL,
    SourceType                 varchar(16)   NOT NULL,   /* WIP_UNCONSUMED -> quarantine o PART ; CONSUMED_TRACED -> scrap truy vet */
    HandlingUnitId             bigint        NOT NULL,
    PartNo                     nvarchar(100) NOT NULL,
    MaterialLotId              bigint        NOT NULL,
    Quantity                   decimal(19,6) NOT NULL,
    FromSlotId                 int           NULL,
    QuarantineSlotId           int           NULL,
    ReceiveTransactionId       bigint        NULL,
    ConsumeEventId             bigint        NULL,       /* FVN_HandlingUnitMaterialEvent CONSUME_FROM_WIP */
    ProductionLotId            bigint        NULL,
    MaterialExecutionEventId   bigint        NULL,
    Disposition                varchar(16)   NULL,       /* RETURN_SUPPLIER | SCRAP | RELEASE */
    DispositionTransactionId   bigint        NULL,
    DispositionReason          nvarchar(400) NULL,
    DispositionBy              nvarchar(100) NULL,
    DispositionAtUtc           datetime2(3)  NULL,
    CreatedBy                  nvarchar(100) NOT NULL,
    CreatedAtUtc               datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ComponentNgReturnLine_At DEFAULT(SYSUTCDATETIME()),
    CONSTRAINT FK_FVN_ComponentNgReturnLine_Head FOREIGN KEY (NgReturnId) REFERENCES MES.FVN_ComponentNgReturn(NgReturnId),
    CONSTRAINT FK_FVN_ComponentNgReturnLine_HU FOREIGN KEY (HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
    CONSTRAINT FK_FVN_ComponentNgReturnLine_Lot FOREIGN KEY (MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
    CONSTRAINT FK_FVN_ComponentNgReturnLine_ProdLot FOREIGN KEY (ProductionLotId) REFERENCES MES.FVN_ProductionLot(ProductionLotId),
    CONSTRAINT FK_FVN_ComponentNgReturnLine_Exec FOREIGN KEY (MaterialExecutionEventId) REFERENCES MES.FVN_MaterialExecutionEvent(MaterialExecutionEventId),
    CONSTRAINT CK_FVN_ComponentNgReturnLine_Qty CHECK (Quantity > 0),
    CONSTRAINT CK_FVN_ComponentNgReturnLine_Disp CHECK (Disposition IS NULL OR Disposition IN ('RETURN_SUPPLIER','SCRAP','RELEASE')),
    CONSTRAINT CK_FVN_ComponentNgReturnLine_Source CHECK (
        (SourceType = 'WIP_UNCONSUMED' AND FromSlotId IS NOT NULL AND QuarantineSlotId IS NOT NULL AND ReceiveTransactionId IS NOT NULL
            AND ConsumeEventId IS NULL AND ProductionLotId IS NULL AND MaterialExecutionEventId IS NULL)
        OR
        (SourceType = 'CONSUMED_TRACED' AND ConsumeEventId IS NOT NULL AND ProductionLotId IS NOT NULL AND MaterialExecutionEventId IS NOT NULL
            AND FromSlotId IS NULL AND QuarantineSlotId IS NULL AND ReceiveTransactionId IS NULL AND Disposition = 'SCRAP'
            AND DispositionTransactionId IS NULL)
    )
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentNgReturnLine_Head' AND object_id = OBJECT_ID(N'MES.FVN_ComponentNgReturnLine'))
    CREATE INDEX IX_FVN_ComponentNgReturnLine_Head ON MES.FVN_ComponentNgReturnLine (NgReturnId) INCLUDE (PartNo, Quantity, SourceType, Disposition);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentNgReturnLine_Consume' AND object_id = OBJECT_ID(N'MES.FVN_ComponentNgReturnLine'))
    CREATE INDEX IX_FVN_ComponentNgReturnLine_Consume ON MES.FVN_ComponentNgReturnLine (ConsumeEventId) INCLUDE (Quantity);
GO
/* moi phieu NG chi co 1 yeu cau giao bu chua huy */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_FVN_ComponentRequest_OneReplacement' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequest'))
    EXEC(N'CREATE UNIQUE INDEX UX_FVN_ComponentRequest_OneReplacement ON MES.FVN_ComponentRequest (NgReturnId)
           WHERE RequestType = ''REPLACEMENT'' AND Status <> ''CANCELLED''');
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentRequest_NgReturn')
    ALTER TABLE MES.FVN_ComponentRequest ADD CONSTRAINT FK_FVN_ComponentRequest_NgReturn
        FOREIGN KEY (NgReturnId) REFERENCES MES.FVN_ComponentNgReturn(NgReturnId);
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_ComponentRequest_Type')
    ALTER TABLE MES.FVN_ComponentRequest ADD CONSTRAINT CK_FVN_ComponentRequest_Type CHECK (
        (RequestType = 'NORMAL' AND ComponentDemandId IS NOT NULL AND ProductionPlanLineId IS NOT NULL AND NgReturnId IS NULL)
        OR (RequestType = 'REPLACEMENT' AND ComponentDemandId IS NULL AND NgReturnId IS NOT NULL));
GO

/* ===================== 3. HandlingUnit event: NG_RETURN, REPLACEMENT_ISSUE ===================== */
IF COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent', N'ComponentRequestLineId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD ComponentRequestLineId bigint NULL;
IF COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent', N'NgReturnLineId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD NgReturnLineId bigint NULL;
GO
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Type;
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Reference;
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Slots;
GO
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Type
    CHECK (EventType IN ('ISSUE_TO_WIP','CONSUME_FROM_WIP','OPENING_WIP','NG_RETURN','REPLACEMENT_ISSUE'));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Reference CHECK (
      (EventType = 'ISSUE_TO_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NOT NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'CONSUME_FROM_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NOT NULL AND ProductionLotId IS NOT NULL)
   OR (EventType = 'OPENING_WIP' AND InventoryTransactionId IS NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'NG_RETURN' AND InventoryTransactionId IS NOT NULL AND NgReturnLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'REPLACEMENT_ISSUE' AND InventoryTransactionId IS NOT NULL AND ComponentRequestLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Slots CHECK (
      (EventType = 'ISSUE_TO_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL)
   OR (EventType = 'CONSUME_FROM_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NULL)
   OR (EventType = 'OPENING_WIP' AND FromSlotId IS NULL AND ToSlotId IS NOT NULL)
   OR (EventType IN ('NG_RETURN','REPLACEMENT_ISSUE') AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL));
GO

/* So du WIP cua thung: REPLACEMENT_ISSUE la hang cap vao WIP; NG_RETURN la hang roi WIP (tru). */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_HandlingUnitWipBalance;
GO
CREATE VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
       c.PartNo,c.MaterialLotId,ml.LotNo AS LotNo,c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
            THEN x.OpeningWipQty+x.IssuedToWipQty-x.ConsumedQty-x.NgReturnedQty ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
            THEN c.PackedQty-x.OpeningWipQty-x.IssuedToWipQty ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'SPLIT_IN_USE' ELSE 'SPLIT_PART_WIP' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0 THEN 'PART_AVAILABLE'
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'WIP_IN_USE' ELSE 'WIP_AVAILABLE' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN 'NG_RETURNED'
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'CONSUMED'
         ELSE 'NOT_ISSUED' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
 SELECT SUM(CASE WHEN e.EventType='OPENING_WIP' THEN e.Quantity ELSE 0 END) OpeningWipQty,
        SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE') THEN e.Quantity ELSE 0 END) IssuedToWipQty,
        SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) ConsumedQty,
        SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) NgReturnedQty
 FROM MES.FVN_HandlingUnitMaterialEvent e
 WHERE e.HandlingUnitId=h.HandlingUnitId
) x;
GO

/* ConsumeHandlingUnit (186): hang cap bu (REPLACEMENT_ISSUE) phai duoc tinh la hang da cap vao WIP.
   NG_RETURN da duoc xu ly dung boi nhanh ELSE -Quantity (FromSlotId = slot WIP). Vá bằng OBJECT_DEFINITION, có kiểm tra. */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit'));
IF @def IS NULL THROW 59805, 'usp_FVN_ProductionMaterial_ConsumeHandlingUnit is missing (migration 186).', 1;
IF CHARINDEX(N'REPLACEMENT_ISSUE', @def) = 0
BEGIN
    DECLARE @new nvarchar(max) = @def;
    SET @new = REPLACE(@new, N'IN(''OPENING_WIP'',''ISSUE_TO_WIP'')', N'IN(''OPENING_WIP'',''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')');
    SET @new = REPLACE(@new, N'IN(''ISSUE_TO_WIP'',''OPENING_WIP'')', N'IN(''ISSUE_TO_WIP'',''OPENING_WIP'',''REPLACEMENT_ISSUE'')');
    IF CHARINDEX(N'REPLACEMENT_ISSUE', @new) = 0
        THROW 59806, 'Consume procedure text did not match the expected pattern; patch it by hand (see header).', 1;
    DECLARE @p int = CHARINDEX(N'CREATE', @new);
    SET @new = STUFF(@new, @p, 6, N'ALTER');
    EXEC (@new);
END
GO

/* ===================== 4. Net: tru phan WIP dang giu cho giao bu ===================== */
IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandNet', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_ComponentDemandNet;
GO
CREATE FUNCTION MES.fn_FVN_ComponentDemandNet (@ComponentDemandId bigint)
RETURNS TABLE
AS
RETURN
(
    SELECT l.ComponentDemandLineId,
           ISNULL(w.Qty, 0) AS WipStockQty,
           ISNULL(p.Qty, 0) AS PartStockQty,
           CASE WHEN l.RequiredQty - sur.SurplusQty > 0 THEN l.RequiredQty - sur.SurplusQty ELSE 0 END AS NetQty
    FROM MES.FVN_ComponentDemandLine l
    OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS Qty
                 FROM MES.FVN_InventoryBalance b
                 JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                      AND la.AreaCount = 1 AND la.AreaCode = 'WIP'
                 WHERE b.SiteCode = l.SiteCode AND b.PartNo = l.ComponentPartNo AND b.StockState = 'WIP') w
    OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS Qty
                 FROM MES.FVN_InventoryBalance b
                 JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                      AND la.AreaCount = 1 AND la.AreaCode = 'PART'
                 WHERE b.SiteCode = l.SiteCode AND b.PartNo = l.ComponentPartNo AND b.StockState = 'AVAILABLE') p
    /* WIP da cap cho yeu cau GIAO BU chua dong: khong phai surplus cua nhu cau BOM */
    OUTER APPLY (SELECT SUM(rl.IssuedQty) AS Qty
                 FROM MES.FVN_ComponentRequestLine rl
                 JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId
                 WHERE r.RequestType = 'REPLACEMENT' AND r.Status <> 'CANCELLED' AND r.ReplacementConsumedAtUtc IS NULL
                   AND r.SiteCode = l.SiteCode AND rl.ComponentPartNo = l.ComponentPartNo) rep
    CROSS APPLY (SELECT CASE WHEN ISNULL(w.Qty, 0) - l.IssuedQty - ISNULL(rep.Qty, 0) > 0
                             THEN ISNULL(w.Qty, 0) - l.IssuedQty - ISNULL(rep.Qty, 0) ELSE 0 END AS SurplusQty) sur
    WHERE l.ComponentDemandId = @ComponentDemandId AND l.SupplyMode = 'BUY'
);
GO

/* ===================== 5. List / Lines / ByPlanLine: nhin thay yeu cau giao bu, khong lan vao dong BOM ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_List', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_List;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentRequest_List
    @SiteCode nvarchar(30),
    @Status varchar(16) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.ComponentRequestId, r.RequestNo, r.SiteCode, r.Status, r.ProductionPlanLineId,
           p.PlanNo, l.ProductPartNo, ip.Description AS ProductDescription, l.ProductionLineCode, l.PlannedQty,
           r.NeededAtUtc, r.RequestedBy, r.RequestedAtUtc, r.Note, r.ClosedAtUtc, r.CancelReason,
           t.LineCount, t.RequestedQty, t.IssuedQty, t.RequestedQty - t.IssuedQty AS OpenQty,
           r.RequestType, ng.NgReturnNo, ng.DefectTicketNo
    FROM MES.FVN_ComponentRequest r
    LEFT JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = r.ProductionPlanLineId
    LEFT JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = l.SiteCode AND ip.PartNo = l.ProductPartNo
    LEFT JOIN MES.FVN_ComponentNgReturn ng ON ng.NgReturnId = r.NgReturnId
    CROSS APPLY (SELECT COUNT(*) AS LineCount, SUM(rl.RequestedQty) AS RequestedQty, SUM(rl.IssuedQty) AS IssuedQty
                 FROM MES.FVN_ComponentRequestLine rl WHERE rl.ComponentRequestId = r.ComponentRequestId) t
    WHERE r.SiteCode = @SiteCode
      AND ((@Status IS NULL AND r.Status IN ('REQUESTED','PARTIAL')) OR @Status = 'ALL' OR r.Status = @Status)
    ORDER BY CASE r.Status WHEN 'REQUESTED' THEN 0 WHEN 'PARTIAL' THEN 1 ELSE 2 END, r.NeededAtUtc, r.RequestedAtUtc;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Lines', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Lines;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentRequest_Lines
    @SiteCode nvarchar(30),
    @ComponentRequestId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT rl.ComponentRequestLineId, rl.ComponentDemandLineId, rl.ComponentPartNo, ip.Description AS ComponentDescription,
           rl.UomCode, rl.RequestedQty, rl.IssuedQty, rl.RequestedQty - rl.IssuedQty AS OpenQty,
           ISNULL(stock.AvailableQty, 0) AS PartStockQty, d.OperationNo
    FROM MES.FVN_ComponentRequestLine rl
    JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId
    LEFT JOIN MES.FVN_ComponentDemandLine d ON d.ComponentDemandLineId = rl.ComponentDemandLineId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = r.SiteCode AND ip.PartNo = rl.ComponentPartNo
    OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS AvailableQty
                 FROM MES.FVN_InventoryBalance b
                 JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode = b.SiteCode AND loc.LocationNo = b.LocationNo
                 JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = loc.SiteCode AND la.LocationNo = loc.LocationNo AND la.AreaCount = 1 AND la.AreaCode = 'PART'
                 WHERE b.SiteCode = r.SiteCode AND b.PartNo = rl.ComponentPartNo AND b.StockState = 'AVAILABLE') stock
    WHERE rl.ComponentRequestId = @ComponentRequestId AND r.SiteCode = @SiteCode
    ORDER BY rl.ComponentPartNo;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_ByPlanLine', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_ByPlanLine;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentRequest_ByPlanLine
    @SiteCode nvarchar(30),
    @ProductionPlanLineId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT rl.ComponentDemandLineId, SUM(rl.RequestedQty - rl.IssuedQty) AS RequestedOpenQty,
           MIN(r.RequestNo) AS FirstRequestNo
    FROM MES.FVN_ComponentRequest r
    JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestId = r.ComponentRequestId
    WHERE r.SiteCode = @SiteCode AND r.ProductionPlanLineId = @ProductionPlanLineId
      AND r.RequestType = 'NORMAL' AND r.Status IN ('REQUESTED','PARTIAL')
    GROUP BY rl.ComponentDemandLineId;
END
GO

/* ===================== 6. Procedures phieu NG ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_Open', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_Open;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_Open
    @SiteCode nvarchar(30), @DefectTicketNo nvarchar(60), @ProductionPlanLineId bigint = NULL,
    @ActorCode nvarchar(100), @Reason nvarchar(400) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@DefectTicketNo)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 59810, 'Ma phieu xu ly bat thuong va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Id bigint, @No nvarchar(40);
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK)
                   WHERE SiteCode = @SiteCode AND DefectTicketNo = @DefectTicketNo AND Status <> 'CANCELLED')
            THROW 59811, 'Phieu xu ly bat thuong nay da co phieu NG linh kien.', 1;
        INSERT MES.FVN_ComponentNgReturn (NgReturnNo, SiteCode, DefectTicketNo, ProductionPlanLineId, Reason, CreatedBy)
        VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @SiteCode, LTRIM(RTRIM(@DefectTicketNo)), @ProductionPlanLineId, @Reason, LTRIM(RTRIM(@ActorCode)));
        SET @Id = SCOPE_IDENTITY();
        SET @No = N'NG' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @Id), 5);
        UPDATE MES.FVN_ComponentNgReturn SET NgReturnNo = @No WHERE NgReturnId = @Id;
        COMMIT;
        SELECT @Id AS NgReturnId, @No AS NgReturnNo;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Huong 3: NG con o WIP (chua tieu hao) -> quarantine tai PART. Quyen MES.COMPONENT_NG_RECEIVE duoc kiem o tang C#. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_ReceiveWip', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_ReceiveWip;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_ReceiveWip
    @SiteCode nvarchar(30), @NgReturnId bigint, @HandlingUnitQrPayload nvarchar(120), @Quantity decimal(19,6),
    @FromSlotId int, @QuarantineSlotId int, @ActorCode nvarchar(100), @IdempotencyKey nvarchar(160)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 59820, 'So luong duong, idempotency key va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @NgNo nvarchar(40), @HuId bigint, @PartNo nvarchar(100), @LotId bigint,
                @WipRemaining decimal(19,6), @FromArea varchar(30), @ToArea varchar(30), @TxnId bigint, @LineId bigint,
                @Key nvarchar(180) = N'NGRET:' + @IdempotencyKey;

        SELECT @Status = Status, @NgNo = NgReturnNo FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK)
        WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 59821, 'Khong tim thay phieu NG linh kien.', 1;
        IF @Status IN ('DISPOSED','CANCELLED') THROW 59822, 'Phieu NG da dong hoac da huy.', 1;

        IF EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key)
        BEGIN
            SELECT e.NgReturnLineId, e.InventoryTransactionId, e.Quantity FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.IdempotencyKey = @Key;
            COMMIT; RETURN;
        END;

        SELECT @HuId = h.HandlingUnitId, @PartNo = c.PartNo, @LotId = c.MaterialLotId
        FROM MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
        WHERE h.SiteCode = @SiteCode AND h.QrPayload = @HandlingUnitQrPayload AND h.HandlingUnitStatus = 'SEALED';
        IF @HuId IS NULL THROW 59823, 'Thung khong ton tai, khac Site hoac chua SEALED.', 1;

        SELECT @WipRemaining = WipRemainingQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId = @HuId;
        IF @Quantity > ISNULL(@WipRemaining, 0)
            THROW 59824, 'So luong NG vuot so luong con lai cua thung tai WIP. Phan da tieu hao phai di theo huong scrap truy vet (usp_FVN_ComponentNgReturn_ScrapConsumed).', 1;

        SELECT @FromArea = la.AreaCode FROM dbo.FVN_SlotMesLocation sm
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1
        WHERE sm.SiteCode = @SiteCode AND sm.SlotId = @FromSlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1;
        SELECT @ToArea = la.AreaCode FROM dbo.FVN_SlotMesLocation sm
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1
        WHERE sm.SiteCode = @SiteCode AND sm.SlotId = @QuarantineSlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1;
        IF @FromArea IS NULL OR @FromArea <> 'WIP' THROW 59825, 'Slot nguon phai thuoc khu vuc WIP.', 1;
        IF @ToArea IS NULL OR @ToArea <> 'PART' THROW 59826, 'Slot quarantine phai thuoc khu vuc PART.', 1;

        EXEC dbo.usp_FVN_PCTP_PostStockMovement
             @SiteCode = @SiteCode, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = 'QUARANTINE',
             @Quantity = @Quantity, @ReferenceType = 'COMPONENT_NG_RETURN', @IdempotencyKey = @Key, @ActorCode = @ActorCode,
             @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @FromSlotId, @ToSlotId = @QuarantineSlotId,
             @FromStockState = 'WIP', @ToStockState = 'QUARANTINE', @ReferenceNo = @NgNo;
        IF @TxnId IS NULL THROW 59827, 'Khong nhan duoc InventoryTransactionId sau khi ghi so.', 1;

        INSERT MES.FVN_ComponentNgReturnLine
            (NgReturnId, SourceType, HandlingUnitId, PartNo, MaterialLotId, Quantity, FromSlotId, QuarantineSlotId, ReceiveTransactionId, CreatedBy)
        VALUES (@NgReturnId, 'WIP_UNCONSUMED', @HuId, @PartNo, @LotId, @Quantity, @FromSlotId, @QuarantineSlotId, @TxnId, @ActorCode);
        SET @LineId = SCOPE_IDENTITY();

        INSERT MES.FVN_HandlingUnitMaterialEvent
            (HandlingUnitId, SiteCode, PartNo, MaterialLotId, EventType, Quantity, FromSlotId, ToSlotId,
             InventoryTransactionId, NgReturnLineId, ReferenceNo, IdempotencyKey, ActorCode)
        VALUES (@HuId, @SiteCode, @PartNo, @LotId, 'NG_RETURN', @Quantity, @FromSlotId, @QuarantineSlotId,
                @TxnId, @LineId, @NgNo, @Key, @ActorCode);

        UPDATE MES.FVN_ComponentNgReturn SET Status = 'QUARANTINED' WHERE NgReturnId = @NgReturnId AND Status = 'OPEN';
        COMMIT;
        SELECT @LineId AS NgReturnLineId, @TxnId AS InventoryTransactionId, @Quantity AS Quantity;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Huong 2: NG phat hien sau khi da tieu hao vao san pham -> KHONG tra ve PART, khong movement ton kho.
   Chi ghi scrap co truy vet genealogy tu su kien tieu hao (CONSUME_FROM_WIP -> ProductionLot). */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_ScrapConsumed', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_ScrapConsumed;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_ScrapConsumed
    @SiteCode nvarchar(30), @NgReturnId bigint, @ConsumeEventId bigint, @Quantity decimal(19,6),
    @ActorCode nvarchar(100), @Reason nvarchar(400)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
        THROW 59830, 'So luong duong, nguoi thao tac va ly do la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @HuId bigint, @PartNo nvarchar(100), @LotId bigint, @EvQty decimal(19,6),
                @ProdLotId bigint, @ExecId bigint, @Done decimal(19,6), @LineId bigint;
        SELECT @Status = Status FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK) WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 59831, 'Khong tim thay phieu NG linh kien.', 1;
        IF @Status IN ('DISPOSED','CANCELLED') THROW 59832, 'Phieu NG da dong hoac da huy.', 1;

        SELECT @HuId = e.HandlingUnitId, @PartNo = e.PartNo, @LotId = e.MaterialLotId, @EvQty = e.Quantity,
               @ProdLotId = e.ProductionLotId, @ExecId = e.MaterialExecutionEventId
        FROM MES.FVN_HandlingUnitMaterialEvent e
        WHERE e.HandlingUnitMaterialEventId = @ConsumeEventId AND e.SiteCode = @SiteCode AND e.EventType = 'CONSUME_FROM_WIP';
        IF @HuId IS NULL THROW 59833, 'Khong tim thay su kien tieu hao (CONSUME_FROM_WIP) trong Site nay.', 1;

        SELECT @Done = ISNULL(SUM(Quantity), 0) FROM MES.FVN_ComponentNgReturnLine WITH (UPDLOCK, HOLDLOCK)
        WHERE ConsumeEventId = @ConsumeEventId;
        IF @Quantity > @EvQty - @Done
            THROW 59834, 'So luong NG vuot so luong con co the scrap cua su kien tieu hao nay.', 1;

        INSERT MES.FVN_ComponentNgReturnLine
            (NgReturnId, SourceType, HandlingUnitId, PartNo, MaterialLotId, Quantity, ConsumeEventId, ProductionLotId,
             MaterialExecutionEventId, Disposition, DispositionReason, DispositionBy, DispositionAtUtc, CreatedBy)
        VALUES (@NgReturnId, 'CONSUMED_TRACED', @HuId, @PartNo, @LotId, @Quantity, @ConsumeEventId, @ProdLotId,
                @ExecId, 'SCRAP', @Reason, @ActorCode, SYSUTCDATETIME(), @ActorCode);
        SET @LineId = SCOPE_IDENTITY();
        COMMIT;
        SELECT @LineId AS NgReturnLineId, @ProdLotId AS AffectedProductionLotId, @LotId AS MaterialLotId;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Xu ly tiep hang dang quarantine: tra NCC / scrap / nha dung lai. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_Dispose', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_Dispose;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_Dispose
    @SiteCode nvarchar(30), @NgReturnLineId bigint, @Disposition varchar(16), @ReleaseToSlotId int = NULL,
    @ActorCode nvarchar(100), @Reason nvarchar(400), @IdempotencyKey nvarchar(160)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Disposition NOT IN ('RETURN_SUPPLIER','SCRAP','RELEASE') THROW 59840, 'Huong xu ly khong hop le.', 1;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL
        THROW 59841, 'Ly do, nguoi thao tac va idempotency key la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @NgId bigint, @NgNo nvarchar(40), @Src varchar(16), @Cur varchar(16), @PartNo nvarchar(100), @LotId bigint,
                @Qty decimal(19,6), @QSlot int, @TxnId bigint, @Move varchar(20), @ToArea varchar(30),
                @Key nvarchar(180) = N'NGDISP:' + @IdempotencyKey;
        SELECT @NgId = l.NgReturnId, @NgNo = h.NgReturnNo, @Src = l.SourceType, @Cur = l.Disposition, @PartNo = l.PartNo,
               @LotId = l.MaterialLotId, @Qty = l.Quantity, @QSlot = l.QuarantineSlotId
        FROM MES.FVN_ComponentNgReturnLine l WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
        WHERE l.NgReturnLineId = @NgReturnLineId AND h.SiteCode = @SiteCode;
        IF @NgId IS NULL THROW 59842, 'Khong tim thay dong NG.', 1;
        IF @Src <> 'WIP_UNCONSUMED' THROW 59843, 'Dong scrap truy vet khong co ton quarantine de xu ly.', 1;
        IF @Cur IS NOT NULL THROW 59844, 'Dong NG da duoc xu ly.', 1;

        IF @Disposition = 'RELEASE'
        BEGIN
            SELECT @ToArea = la.AreaCode FROM dbo.FVN_SlotMesLocation sm
            JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1
            WHERE sm.SiteCode = @SiteCode AND sm.SlotId = @ReleaseToSlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1;
            IF @ToArea IS NULL OR @ToArea <> 'PART' THROW 59845, 'Nha dung lai phai ve slot thuoc khu vuc PART.', 1;
            EXEC dbo.usp_FVN_PCTP_PostStockMovement
                 @SiteCode = @SiteCode, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = 'RELEASE', @Quantity = @Qty,
                 @ReferenceType = 'COMPONENT_NG_RETURN', @IdempotencyKey = @Key, @ActorCode = @ActorCode,
                 @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @QSlot, @ToSlotId = @ReleaseToSlotId,
                 @FromStockState = 'QUARANTINE', @ToStockState = 'AVAILABLE', @ReferenceNo = @NgNo;
        END
        ELSE
        BEGIN
            SET @Move = CASE @Disposition WHEN 'SCRAP' THEN 'SCRAP' ELSE 'ISSUE' END;
            EXEC dbo.usp_FVN_PCTP_PostStockMovement
                 @SiteCode = @SiteCode, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = @Move, @Quantity = @Qty,
                 @ReferenceType = 'COMPONENT_NG_RETURN', @IdempotencyKey = @Key, @ActorCode = @ActorCode,
                 @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @QSlot, @FromStockState = 'QUARANTINE', @ReferenceNo = @NgNo;
        END
        IF @TxnId IS NULL THROW 59846, 'Khong nhan duoc InventoryTransactionId sau khi ghi so.', 1;

        UPDATE MES.FVN_ComponentNgReturnLine
        SET Disposition = @Disposition, DispositionTransactionId = @TxnId, DispositionReason = @Reason,
            DispositionBy = @ActorCode, DispositionAtUtc = SYSUTCDATETIME()
        WHERE NgReturnLineId = @NgReturnLineId;

        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentNgReturnLine WHERE NgReturnId = @NgId AND SourceType = 'WIP_UNCONSUMED' AND Disposition IS NULL)
            UPDATE MES.FVN_ComponentNgReturn SET Status = 'DISPOSED' WHERE NgReturnId = @NgId;
        COMMIT;
        SELECT @NgReturnLineId AS NgReturnLineId, @Disposition AS Disposition, @TxnId AS InventoryTransactionId;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Huong 1: yeu cau giao bu RIENG. So luong = NG khong duoc nha dung lai (ca quarantine lan scrap truy vet). */
IF OBJECT_ID(N'MES.usp_FVN_ComponentReplacement_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentReplacement_Create;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentReplacement_Create
    @SiteCode nvarchar(30), @NgReturnId bigint, @RequestedBy nvarchar(100), @NeededAtUtc datetime2(0) = NULL, @Note nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@RequestedBy)), N'') IS NULL THROW 59850, 'RequestedBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @NgNo nvarchar(40), @PlanLineId bigint, @ReqId bigint, @ReqNo nvarchar(40);
        SELECT @Status = Status, @NgNo = NgReturnNo, @PlanLineId = ProductionPlanLineId
        FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK) WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 59851, 'Khong tim thay phieu NG linh kien.', 1;
        IF @Status = 'CANCELLED' THROW 59852, 'Phieu NG da huy.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest WHERE NgReturnId = @NgReturnId AND RequestType = 'REPLACEMENT' AND Status <> 'CANCELLED')
            THROW 59853, 'Phieu NG nay da co yeu cau giao bu.', 1;

        DECLARE @Need TABLE (PartNo nvarchar(100) PRIMARY KEY, UomCode nvarchar(40) NOT NULL, Qty decimal(19,6) NOT NULL);
        INSERT @Need (PartNo, UomCode, Qty)
        SELECT l.PartNo, ISNULL(MAX(ip.UnitMeas), N''), SUM(l.Quantity)
        FROM MES.FVN_ComponentNgReturnLine l
        LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = l.PartNo
        WHERE l.NgReturnId = @NgReturnId AND ISNULL(l.Disposition, N'') <> 'RELEASE'
        GROUP BY l.PartNo;
        IF NOT EXISTS (SELECT 1 FROM @Need) THROW 59854, 'Khong co so luong NG nao can giao bu.', 1;
        IF EXISTS (SELECT 1 FROM @Need WHERE UomCode = N'') THROW 59855, 'Thieu don vi tinh IFS cho linh kien can giao bu.', 1;

        INSERT MES.FVN_ComponentRequest (RequestNo, SiteCode, ComponentDemandId, ProductionPlanLineId, NeededAtUtc, Note, RequestedBy, RequestType, NgReturnId)
        VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @SiteCode, NULL, @PlanLineId, @NeededAtUtc,
                LEFT(N'Giao bu NG ' + @NgNo + ISNULL(N': ' + @Note, N''), 500), LTRIM(RTRIM(@RequestedBy)), 'REPLACEMENT', @NgReturnId);
        SET @ReqId = SCOPE_IDENTITY();
        SET @ReqNo = N'RB' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @ReqId), 5);
        UPDATE MES.FVN_ComponentRequest SET RequestNo = @ReqNo WHERE ComponentRequestId = @ReqId;
        INSERT MES.FVN_ComponentRequestLine (ComponentRequestId, ComponentDemandLineId, ComponentPartNo, UomCode, RequestedQty)
        SELECT @ReqId, NULL, PartNo, UomCode, Qty FROM @Need;
        COMMIT;
        SELECT @ReqId AS ComponentRequestId, @ReqNo AS RequestNo, (SELECT COUNT(*) FROM @Need) AS LineCount, (SELECT SUM(Qty) FROM @Need) AS TotalQty;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Kho PART cap bu theo QR thung: PART -> WIP, KHONG cong FVN_ComponentDemandLine.IssuedQty, khong qua usp_FVN_ComponentIssue_Post. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentReplacement_IssueHandlingUnit;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentReplacement_IssueHandlingUnit
    @SiteCode nvarchar(30), @ComponentRequestId bigint, @HandlingUnitQrPayload nvarchar(120),
    @FromSlotId int, @ToSlotId int, @Quantity decimal(19,6), @IssuedBy nvarchar(100), @IdempotencyKey nvarchar(160)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@IssuedBy)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL
        THROW 59860, 'So luong duong, nguoi xuat va idempotency key la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @ReqNo nvarchar(40), @HuId bigint, @PartNo nvarchar(100), @LotId bigint, @PartNotIssued decimal(19,6),
                @LineId bigint, @LineOpen decimal(19,6), @FromArea varchar(30), @ToArea varchar(30), @TxnId bigint,
                @Key nvarchar(180) = N'REPL:' + @IdempotencyKey;

        SELECT @Status = Status, @ReqNo = RequestNo FROM MES.FVN_ComponentRequest WITH (UPDLOCK, HOLDLOCK)
        WHERE ComponentRequestId = @ComponentRequestId AND SiteCode = @SiteCode AND RequestType = 'REPLACEMENT';
        IF @Status IS NULL THROW 59861, 'Khong tim thay yeu cau giao bu.', 1;
        IF @Status NOT IN ('REQUESTED','PARTIAL') THROW 59862, 'Yeu cau giao bu khong con o trang thai cho cap.', 1;

        IF EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key)
        BEGIN
            SELECT e.ComponentRequestLineId, e.InventoryTransactionId, e.Quantity FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.IdempotencyKey = @Key;
            COMMIT; RETURN;
        END;

        SELECT @HuId = h.HandlingUnitId, @PartNo = c.PartNo, @LotId = c.MaterialLotId
        FROM MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
        WHERE h.SiteCode = @SiteCode AND h.QrPayload = @HandlingUnitQrPayload AND h.HandlingUnitStatus = 'SEALED';
        IF @HuId IS NULL THROW 59863, 'Thung khong ton tai, khac Site hoac chua SEALED.', 1;

        SELECT @LineId = rl.ComponentRequestLineId, @LineOpen = rl.RequestedQty - rl.IssuedQty
        FROM MES.FVN_ComponentRequestLine rl WITH (UPDLOCK, HOLDLOCK)
        WHERE rl.ComponentRequestId = @ComponentRequestId AND rl.ComponentPartNo = @PartNo AND rl.RequestedQty > rl.IssuedQty;
        IF @LineId IS NULL THROW 59864, 'Thung khong khop linh kien con thieu cua yeu cau giao bu.', 1;
        IF @Quantity > @LineOpen THROW 59865, 'So luong cap vuot phan con thieu cua yeu cau giao bu.', 1;

        SELECT @PartNotIssued = PartNotIssuedQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId = @HuId;
        IF @Quantity > ISNULL(@PartNotIssued, 0) THROW 59866, 'So luong cap vuot so luong thung con tai PART (chua cap vao WIP).', 1;

        SELECT @FromArea = la.AreaCode FROM dbo.FVN_SlotMesLocation sm
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1
        WHERE sm.SiteCode = @SiteCode AND sm.SlotId = @FromSlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1;
        SELECT @ToArea = la.AreaCode FROM dbo.FVN_SlotMesLocation sm
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1
        WHERE sm.SiteCode = @SiteCode AND sm.SlotId = @ToSlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1;
        IF @FromArea IS NULL OR @FromArea <> 'PART' THROW 59867, 'Slot nguon phai thuoc khu vuc PART.', 1;
        IF @ToArea IS NULL OR @ToArea <> 'WIP' THROW 59868, 'Slot dich phai thuoc khu vuc WIP.', 1;

        EXEC dbo.usp_FVN_PCTP_PostStockMovement
             @SiteCode = @SiteCode, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = 'MOVE', @Quantity = @Quantity,
             @ReferenceType = 'COMPONENT_REPLACEMENT', @IdempotencyKey = @Key, @ActorCode = @IssuedBy,
             @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @FromSlotId, @ToSlotId = @ToSlotId,
             @FromStockState = 'AVAILABLE', @ToStockState = 'WIP', @ReferenceNo = @ReqNo;
        IF @TxnId IS NULL THROW 59869, 'Khong nhan duoc InventoryTransactionId sau khi ghi so.', 1;

        INSERT MES.FVN_HandlingUnitMaterialEvent
            (HandlingUnitId, SiteCode, PartNo, MaterialLotId, EventType, Quantity, FromSlotId, ToSlotId,
             InventoryTransactionId, ComponentRequestLineId, ReferenceNo, IdempotencyKey, ActorCode)
        VALUES (@HuId, @SiteCode, @PartNo, @LotId, 'REPLACEMENT_ISSUE', @Quantity, @FromSlotId, @ToSlotId,
                @TxnId, @LineId, @ReqNo, @Key, @IssuedBy);

        UPDATE MES.FVN_ComponentRequestLine SET IssuedQty = IssuedQty + @Quantity WHERE ComponentRequestLineId = @LineId;
        UPDATE r
        SET Status = CASE WHEN x.OpenLines = 0 THEN 'ISSUED' ELSE 'PARTIAL' END,
            ClosedAtUtc = CASE WHEN x.OpenLines = 0 THEN SYSUTCDATETIME() ELSE NULL END
        FROM MES.FVN_ComponentRequest r
        CROSS APPLY (SELECT COUNT(*) AS OpenLines FROM MES.FVN_ComponentRequestLine rl
                     WHERE rl.ComponentRequestId = r.ComponentRequestId AND rl.RequestedQty > rl.IssuedQty) x
        WHERE r.ComponentRequestId = @ComponentRequestId;
        COMMIT;
        SELECT @LineId AS ComponentRequestLineId, @TxnId AS InventoryTransactionId, @Quantity AS IssuedQty;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* San xuat xac nhan da dung het hang cap bu -> thoi giu cho trong net (fn_FVN_ComponentDemandNet). */
IF OBJECT_ID(N'MES.usp_FVN_ComponentReplacement_Close', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentReplacement_Close;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentReplacement_Close
    @SiteCode nvarchar(30), @ComponentRequestId bigint, @ClosedBy nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ClosedBy)), N'') IS NULL THROW 59870, 'ClosedBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @PlanLineId bigint;
        SELECT @Status = Status, @PlanLineId = ProductionPlanLineId FROM MES.FVN_ComponentRequest WITH (UPDLOCK, HOLDLOCK)
        WHERE ComponentRequestId = @ComponentRequestId AND SiteCode = @SiteCode AND RequestType = 'REPLACEMENT';
        IF @Status IS NULL THROW 59871, 'Khong tim thay yeu cau giao bu.', 1;
        IF @Status <> 'ISSUED' THROW 59872, 'Chi dong khi kho da cap du yeu cau giao bu (ISSUED).', 1;
        UPDATE MES.FVN_ComponentRequest SET ReplacementConsumedAtUtc = SYSUTCDATETIME()
        WHERE ComponentRequestId = @ComponentRequestId AND ReplacementConsumedAtUtc IS NULL;
        IF @PlanLineId IS NOT NULL EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ProductionPlanLineId = @PlanLineId;
        COMMIT;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Doc cho khung quy trinh xu ly hang loi: dong NG + trang thai yeu cau giao bu cua phieu */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_Get', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_Get;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_Get @SiteCode nvarchar(30), @DefectTicketNo nvarchar(60)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.NgReturnId, h.NgReturnNo, h.DefectTicketNo, h.Status AS NgStatus, h.ProductionPlanLineId,
           r.ComponentRequestId, r.RequestNo AS ReplacementRequestNo, r.Status AS ReplacementStatus
    FROM MES.FVN_ComponentNgReturn h
    LEFT JOIN MES.FVN_ComponentRequest r ON r.NgReturnId = h.NgReturnId AND r.RequestType = 'REPLACEMENT' AND r.Status <> 'CANCELLED'
    WHERE h.SiteCode = @SiteCode AND h.DefectTicketNo = @DefectTicketNo AND h.Status <> 'CANCELLED';

    SELECT l.NgReturnLineId, l.SourceType, l.PartNo, ml.LotNo, l.Quantity, l.Disposition, l.ProductionLotId, l.ReceiveTransactionId, l.DispositionTransactionId
    FROM MES.FVN_ComponentNgReturnLine l
    JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = l.MaterialLotId
    WHERE h.SiteCode = @SiteCode AND h.DefectTicketNo = @DefectTicketNo AND h.Status <> 'CANCELLED'
    ORDER BY l.NgReturnLineId;
END
GO

/* ===================== 7. Khung xu ly bat thuong: them nguon LinhKienNG = 3 ===================== */
IF OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuong', N'U') IS NOT NULL
   AND EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_PhieuXuLyBatThuong_Nguon'
               AND parent_object_id = OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuong'))
BEGIN
    ALTER TABLE dbo.FVN_PhieuXuLyBatThuong DROP CONSTRAINT CK_FVN_PhieuXuLyBatThuong_Nguon;
    ALTER TABLE dbo.FVN_PhieuXuLyBatThuong WITH CHECK
        ADD CONSTRAINT CK_FVN_PhieuXuLyBatThuong_Nguon CHECK (Nguon IN (1, 2, 3));
END
GO

INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
VALUES ('192', N'Component NG return: quarantine at PART, traced scrap for consumed material, isolated replacement request excluded from net');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192';
GO
