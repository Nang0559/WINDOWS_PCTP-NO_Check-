/*
 Migration 184: yeu cau linh kien = BOM - ton linh kien dang co o WIP, yeu cau cap tu kho PART.

 Truoc 184 (sai):  MES.FVN_ComponentDemandLine.NetRequiredQty = RequiredQty - TON KHO PART (033/096/034), nen:
   - man hinh "Dieu hanh san xuat" (Control Tower) hien "Ton kho PART", "Can cap" = BOM, "Con thiếu" = BOM (vi PART = 0)  -> khong khop thuc te;
   - man hinh "Yeu cau linh kien & xuat PART -> WIP" liet ke theo ke hoach FIRM (nhu cau sinh san luc FIRM), khong phai theo phieu SX da gui.
 Sau 184 (dung):
   Need = RequiredQty(BOM) - WipSurplus,  WipSurplus = max(0, TonWIP - IssuedQty)      (hang da cap PART->WIP cua dong nay dang nam trong ton WIP,
   nen khong tru hai lan; hang da tieu hao thi khong bi yeu cau lai).  Chi ap dung dong SupplyMode='BUY' (MAKE da la WIP).
   NetRequiredQty duoc tinh lai (a) khi sinh nhu cau (trigger tren dong nhu cau), (b) khi xem chi tiet BOM (usp_FVN_ComponentDemand_ListV2),
   (c) ngay truoc khi gui yeu cau (usp_FVN_ComponentRequest_Create). PartAvailableQty giu lai = ton PART (chi de tham khao), WipAvailableQty = ton WIP.
   Phieu yeu cau (183) vi vay chi gom phan THIEU so voi WIP, gui sang kho PART; kho PART xuat PART -> WIP (033, khong doi), trigger 183 tu tru yeu cau.

 Khong doi bang 183, khong sua usp_FVN_ComponentIssue_Post / usp_FVN_GenerateComponentDemand*. Them 1 cot, 1 function, 1 procedure, 1 trigger; ALTER 2 procedure.
 SQL Server 2016 compatible. Ap dung sau 183 trong FVN_PCTP. Rollback: Rollback/184_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 54200, 'Migration 184 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183')
    THROW 54201, 'Migration 183 (component request) must be applied first. Apply 183 successfully, verify its ledger row, then rerun 184.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54204, 'MES.usp_FVN_ComponentRequest_Create is missing. Migration 183 is incomplete; do not run 184 until 183 is repaired.', 1;
IF OBJECT_ID(N'MES.vw_FVN_LocationArea', N'V') IS NULL
    THROW 54202, 'MES.vw_FVN_LocationArea is missing (migration 096).', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ListV2', N'P') IS NULL
    THROW 54203, 'MES.usp_FVN_ComponentDemand_ListV2 is missing (migration 034).', 1;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

IF COL_LENGTH(N'MES.FVN_ComponentDemandLine', N'WipAvailableQty') IS NULL
    ALTER TABLE MES.FVN_ComponentDemandLine
        ADD WipAvailableQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_ComponentDemandLine_WipAvail DEFAULT(0);
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 1. tinh ton PART / ton WIP / nhu cau rong cua cac dong BUY trong mot nhu cau ---- */
IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandNet', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_ComponentDemandNet;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
CREATE FUNCTION MES.fn_FVN_ComponentDemandNet (@ComponentDemandId bigint)
RETURNS TABLE
AS
RETURN
(
    SELECT l.ComponentDemandLineId,
           ISNULL(w.Qty, 0) AS WipStockQty,
           ISNULL(p.Qty, 0) AS PartStockQty,
           CASE WHEN l.RequiredQty - (CASE WHEN ISNULL(w.Qty, 0) - l.IssuedQty > 0 THEN ISNULL(w.Qty, 0) - l.IssuedQty ELSE 0 END) > 0
                THEN l.RequiredQty - (CASE WHEN ISNULL(w.Qty, 0) - l.IssuedQty > 0 THEN ISNULL(w.Qty, 0) - l.IssuedQty ELSE 0 END)
                ELSE 0 END AS NetQty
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
    WHERE l.ComponentDemandId = @ComponentDemandId AND l.SupplyMode = 'BUY'
);
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 2. ghi lai ton WIP / ton PART / NetRequiredQty vao dong nhu cau (NULL, NULL = tat ca nhu cau chua huy) ---- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_RefreshNet', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentDemand_RefreshNet AS RETURN 0;');
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentDemand_RefreshNet
    @ComponentDemandId bigint = NULL,
    @ProductionPlanLineId bigint = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ids TABLE (ComponentDemandId bigint PRIMARY KEY);
    INSERT @Ids (ComponentDemandId)
    SELECT h.ComponentDemandId
    FROM MES.FVN_ComponentDemandHeader h
    WHERE h.Status <> 'CANCELLED'
      AND (@ComponentDemandId IS NULL OR h.ComponentDemandId = @ComponentDemandId)
      AND (@ProductionPlanLineId IS NULL OR h.ProductionPlanLineId = @ProductionPlanLineId);

    UPDATE l
    SET l.WipAvailableQty = n.WipStockQty,
        l.PartAvailableQty = n.PartStockQty,
        l.NetRequiredQty = n.NetQty
    FROM MES.FVN_ComponentDemandLine l
    JOIN @Ids i ON i.ComponentDemandId = l.ComponentDemandId
    CROSS APPLY (SELECT x.WipStockQty, x.PartStockQty, x.NetQty
                 FROM MES.fn_FVN_ComponentDemandNet(l.ComponentDemandId) x
                 WHERE x.ComponentDemandLineId = l.ComponentDemandLineId) n
    WHERE l.WipAvailableQty <> n.WipStockQty OR l.PartAvailableQty <> n.PartStockQty OR l.NetRequiredQty <> n.NetQty;

    /* trang thai header theo phan con thieu moi */
    UPDATE h
    SET h.Status = CASE WHEN x.Outstanding = 0 THEN 'FULFILLED'
                        WHEN x.IssuedTotal > 0 THEN 'PARTIAL' ELSE 'OPEN' END
    FROM MES.FVN_ComponentDemandHeader h
    JOIN @Ids i ON i.ComponentDemandId = h.ComponentDemandId
    CROSS APPLY (SELECT SUM(CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN 1 ELSE 0 END) AS Outstanding,
                        SUM(l.IssuedQty) AS IssuedTotal
                 FROM MES.FVN_ComponentDemandLine l WHERE l.ComponentDemandId = h.ComponentDemandId) x
    WHERE h.Status IN ('OPEN', 'PARTIAL', 'FULFILLED')
      AND h.Status <> CASE WHEN x.Outstanding = 0 THEN 'FULFILLED' WHEN x.IssuedTotal > 0 THEN 'PARTIAL' ELSE 'OPEN' END;
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 3. dong nhu cau moi sinh ra (luc FIRM): tinh ngay theo ton WIP ---- */
IF OBJECT_ID(N'MES.tr_FVN_ComponentDemandLine_NetAgainstWip', N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ComponentDemandLine_NetAgainstWip;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
CREATE TRIGGER MES.tr_FVN_ComponentDemandLine_NetAgainstWip
ON MES.FVN_ComponentDemandLine
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE l
    SET l.WipAvailableQty = n.WipStockQty,
        l.PartAvailableQty = n.PartStockQty,
        l.NetRequiredQty = n.NetQty
    FROM MES.FVN_ComponentDemandLine l
    JOIN inserted ins ON ins.ComponentDemandLineId = l.ComponentDemandLineId
    CROSS APPLY MES.fn_FVN_ComponentDemandNet(l.ComponentDemandId) n
    WHERE n.ComponentDemandLineId = l.ComponentDemandLineId;
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 4. chi tiet BOM cho Control Tower: them ton WIP, da yeu cau (dang mo); tinh lai truoc khi doc ---- */
ALTER PROCEDURE MES.usp_FVN_ComponentDemand_ListV2 @ProductionPlanLineId bigint
AS
BEGIN
    SET NOCOUNT ON;
    EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ProductionPlanLineId = @ProductionPlanLineId;
    SELECT h.ComponentDemandId, h.Status AS DemandStatus, l.ComponentDemandLineId,
           l.ComponentPartNo, ip.Description AS ComponentDescription, l.RequiredQty,
           l.PartAvailableQty, l.WipAvailableQty AS WipStockQty,
           l.NetRequiredQty, l.IssuedQty,
           CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END AS OutstandingQty,
           l.UomCode, l.OperationNo, l.SupplyMode, l.SourceAreaCode
    FROM MES.FVN_ComponentDemandHeader h
    JOIN MES.FVN_ComponentDemandLine l ON l.ComponentDemandId = h.ComponentDemandId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = l.SiteCode AND ip.PartNo = l.ComponentPartNo
    WHERE h.ProductionPlanLineId = @ProductionPlanLineId
    ORDER BY l.ComponentPartNo;
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 5. gui yeu cau: tinh lai theo ton WIP ngay luc gui (copy 183, them buoc RefreshNet) ---- */
ALTER PROCEDURE MES.usp_FVN_ComponentRequest_Create
    @ProductionPlanLineId bigint,
    @RequestedBy nvarchar(100),
    @NeededAtUtc datetime2(0) = NULL,
    @Note nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @ProductionPlanLineId <= 0 THROW 54110, 'ProductionPlanLineId must be positive.', 1;
    IF NULLIF(LTRIM(RTRIM(@RequestedBy)), N'') IS NULL THROW 54111, 'RequestedBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @DemandId bigint, @Site nvarchar(30), @RequestId bigint, @No nvarchar(40);

        SELECT @DemandId = h.ComponentDemandId, @Site = h.SiteCode
        FROM MES.FVN_ComponentDemandHeader h WITH (UPDLOCK, HOLDLOCK)
        WHERE h.ProductionPlanLineId = @ProductionPlanLineId AND h.Status <> 'CANCELLED';
        IF @DemandId IS NULL THROW 54112, 'Dong ke hoach chua co nhu cau linh kien theo BOM (chua FIRM hoac chua sinh demand).', 1;

        /* nhu cau rong = BOM - ton WIP hien co (184) */
        EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;

        DECLARE @Need TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100), UomCode nvarchar(40), Qty decimal(19,6));
        INSERT @Need (ComponentDemandLineId, ComponentPartNo, UomCode, Qty)
        SELECT l.ComponentDemandLineId, l.ComponentPartNo, l.UomCode,
               (CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END) - ISNULL(rq.OpenQty, 0)
        FROM MES.FVN_ComponentDemandLine l
        OUTER APPLY (SELECT SUM(rl.RequestedQty - rl.IssuedQty) AS OpenQty
                     FROM MES.FVN_ComponentRequestLine rl
                     JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN ('REQUESTED','PARTIAL')
                     WHERE rl.ComponentDemandLineId = l.ComponentDemandLineId) rq
        WHERE l.ComponentDemandId = @DemandId
          AND l.SupplyMode = 'BUY'   /* linh kien tu san xuat (MAKE) da la WIP, khong yeu cau kho PART */
          AND (CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END) - ISNULL(rq.OpenQty, 0) > 0;

        IF NOT EXISTS (SELECT 1 FROM @Need)
            THROW 54113, 'Khong con linh kien can yeu cau: ton WIP da du hoac da co yeu cau dang mo cho toan bo phan con thieu.', 1;

        INSERT MES.FVN_ComponentRequest (RequestNo, SiteCode, ComponentDemandId, ProductionPlanLineId, NeededAtUtc, Note, RequestedBy)
        VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @Site, @DemandId, @ProductionPlanLineId, @NeededAtUtc, @Note, LTRIM(RTRIM(@RequestedBy)));
        SET @RequestId = SCOPE_IDENTITY();
        SET @No = N'RQ' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @RequestId), 5);
        UPDATE MES.FVN_ComponentRequest SET RequestNo = @No WHERE ComponentRequestId = @RequestId;

        INSERT MES.FVN_ComponentRequestLine (ComponentRequestId, ComponentDemandLineId, ComponentPartNo, UomCode, RequestedQty)
        SELECT @RequestId, ComponentDemandLineId, ComponentPartNo, UomCode, Qty FROM @Need;

        COMMIT TRANSACTION;
        SELECT @RequestId AS ComponentRequestId, @No AS RequestNo, COUNT(*) AS LineCount, SUM(Qty) AS TotalQty FROM @Need;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

/* ---- 6. du lieu hien co: tinh lai theo ton WIP ---- */
EXEC MES.usp_FVN_ComponentDemand_RefreshNet;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '184')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('184', N'Component request: nhu cau rong = BOM - ton WIP, yeu cau cap tu kho PART');
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '184';
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') OR OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NULL
    THROW 54205, 'Migration 184 stopped: migration 183 is not fully applied. Apply/repair 183, then rerun 184.', 1;
GO
