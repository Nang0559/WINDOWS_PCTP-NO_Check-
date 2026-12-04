/*
 Migration 183: "Request linh kien" - san xuat gui yeu cau cap linh kien sang kho Linh kien (PART).

 Luong (theo kien truc Bravo):
   1. FIRM -> tao nhu cau linh kien theo BOM (MES.FVN_ComponentDemandHeader/Line, da co tu 033/038).
   2. San xuat bam "YEU CAU LINH KIEN" tren Control Tower -> MES.usp_FVN_ComponentRequest_Create tao 1 phieu yeu cau
      (MES.FVN_ComponentRequest/Line) cho phan CON THIEU (NetRequiredQty - IssuedQty - phan da yeu cau nhung chua cap).
   3. Kho Linh kien thay phieu, xuat PART -> WIP bang MES.usp_FVN_ComponentIssue_Post (khong doi). Trigger
      MES.tr_FVN_ComponentIssueLine_AllocateRequest tu dong tru so luong da cap vao cac dong yeu cau mo (FIFO), doi trang thai
      REQUESTED -> PARTIAL -> ISSUED.
   4. San xuat quet QR thung linh kien da cap (dang giu o WIP) de ghi nhan tieu hao (MES.usp_FVN_ProductionMaterial_Consume, khong doi).

 Chi them 2 bang, 5 procedure, 1 trigger, khong sua bang/procedure hien co. Idempotent (tao lai procedure/trigger khi chay lai).
 Quyen dung lai: MES.COMPONENT_DEMAND (CREATE/VIEW) va MES.COMPONENT_ISSUE (CONFIRM); khong them quyen moi.
 SQL Server 2016 compatible. Ap dung sau 034 va 181 trong FVN_PCTP. Rollback: Rollback/183_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 54100, 'Migration 183 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 54101, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentDemandHeader', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentDemandLine', N'U') IS NULL
    THROW 54102, 'Component-demand tables are missing (migration 033).', 1;
IF COL_LENGTH(N'MES.FVN_ComponentDemandLine', N'SupplyMode') IS NULL
    THROW 54103, 'MES.FVN_ComponentDemandLine.SupplyMode is missing (migration 034).', 1;
IF OBJECT_ID(N'MES.FVN_ComponentIssueLine', N'U') IS NULL
    THROW 54104, 'MES.FVN_ComponentIssueLine is missing (migration 033).', 1;
GO

IF OBJECT_ID(N'MES.FVN_ComponentRequest', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentRequest
(
    ComponentRequestId   bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentRequest PRIMARY KEY,
    RequestNo            nvarchar(40)  NOT NULL,
    SiteCode             nvarchar(30)  NOT NULL,
    ComponentDemandId    bigint        NOT NULL,
    ProductionPlanLineId bigint        NOT NULL,
    Status               varchar(16)   NOT NULL CONSTRAINT DF_FVN_ComponentRequest_Status DEFAULT('REQUESTED'),
    NeededAtUtc          datetime2(0)  NULL,
    Note                 nvarchar(500) NULL,
    RequestedBy          nvarchar(100) NOT NULL,
    RequestedAtUtc       datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ComponentRequest_At DEFAULT(SYSUTCDATETIME()),
    ClosedAtUtc          datetime2(3)  NULL,
    CancelReason         nvarchar(500) NULL,
    CONSTRAINT UQ_FVN_ComponentRequest_No UNIQUE (SiteCode, RequestNo),
    CONSTRAINT FK_FVN_ComponentRequest_Demand FOREIGN KEY (ComponentDemandId) REFERENCES MES.FVN_ComponentDemandHeader(ComponentDemandId),
    CONSTRAINT FK_FVN_ComponentRequest_PlanLine FOREIGN KEY (ProductionPlanLineId) REFERENCES MES.FVN_ProductionPlanLine(ProductionPlanLineId),
    CONSTRAINT CK_FVN_ComponentRequest_Status CHECK (Status IN ('REQUESTED','PARTIAL','ISSUED','CANCELLED'))
);
GO
IF OBJECT_ID(N'MES.FVN_ComponentRequestLine', N'U') IS NULL
CREATE TABLE MES.FVN_ComponentRequestLine
(
    ComponentRequestLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentRequestLine PRIMARY KEY,
    ComponentRequestId     bigint        NOT NULL,
    ComponentDemandLineId  bigint        NOT NULL,
    ComponentPartNo        nvarchar(100) NOT NULL,
    UomCode                nvarchar(40)  NOT NULL,
    RequestedQty           decimal(19,6) NOT NULL,
    IssuedQty              decimal(19,6) NOT NULL CONSTRAINT DF_FVN_ComponentRequestLine_Issued DEFAULT(0),
    CONSTRAINT FK_FVN_ComponentRequestLine_Header FOREIGN KEY (ComponentRequestId) REFERENCES MES.FVN_ComponentRequest(ComponentRequestId),
    CONSTRAINT FK_FVN_ComponentRequestLine_Demand FOREIGN KEY (ComponentDemandLineId) REFERENCES MES.FVN_ComponentDemandLine(ComponentDemandLineId),
    CONSTRAINT CK_FVN_ComponentRequestLine_Qty CHECK (RequestedQty > 0 AND IssuedQty >= 0 AND IssuedQty <= RequestedQty)
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentRequestLine_Demand' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequestLine'))
    CREATE INDEX IX_FVN_ComponentRequestLine_Demand ON MES.FVN_ComponentRequestLine (ComponentDemandLineId) INCLUDE (ComponentRequestId, RequestedQty, IssuedQty);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentRequestLine_Header' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequestLine'))
    CREATE INDEX IX_FVN_ComponentRequestLine_Header ON MES.FVN_ComponentRequestLine (ComponentRequestId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentRequest_SiteStatus' AND object_id = OBJECT_ID(N'MES.FVN_ComponentRequest'))
    CREATE INDEX IX_FVN_ComponentRequest_SiteStatus ON MES.FVN_ComponentRequest (SiteCode, Status) INCLUDE (ProductionPlanLineId, RequestedAtUtc);
GO

/* ---- 1. tao yeu cau cho phan con thieu cua mot dong ke hoach ---- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Create;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentRequest_Create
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
            THROW 54113, 'Khong con linh kien can yeu cau: da cap du hoac da co yeu cau dang mo cho toan bo phan con thieu.', 1;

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

/* ---- 2. danh sach yeu cau (kho Linh kien). @Status NULL = dang mo (REQUESTED,PARTIAL); 'ALL' = tat ca ---- */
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
           t.LineCount, t.RequestedQty, t.IssuedQty, t.RequestedQty - t.IssuedQty AS OpenQty
    FROM MES.FVN_ComponentRequest r
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = r.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = l.SiteCode AND ip.PartNo = l.ProductPartNo
    CROSS APPLY (SELECT COUNT(*) AS LineCount, SUM(rl.RequestedQty) AS RequestedQty, SUM(rl.IssuedQty) AS IssuedQty
                 FROM MES.FVN_ComponentRequestLine rl WHERE rl.ComponentRequestId = r.ComponentRequestId) t
    WHERE r.SiteCode = @SiteCode
      AND ((@Status IS NULL AND r.Status IN ('REQUESTED','PARTIAL')) OR @Status = 'ALL' OR r.Status = @Status)
    ORDER BY CASE r.Status WHEN 'REQUESTED' THEN 0 WHEN 'PARTIAL' THEN 1 ELSE 2 END, r.NeededAtUtc, r.RequestedAtUtc;
END
GO

/* ---- 3. dong chi tiet cua mot yeu cau, kem ton kho PART hien tai ---- */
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
    JOIN MES.FVN_ComponentDemandLine d ON d.ComponentDemandLineId = rl.ComponentDemandLineId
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

/* ---- 4. so luong da yeu cau (dang mo) theo dong nhu cau, de Control Tower hien "Da yeu cau" ---- */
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
    WHERE r.SiteCode = @SiteCode AND r.ProductionPlanLineId = @ProductionPlanLineId AND r.Status IN ('REQUESTED','PARTIAL')
    GROUP BY rl.ComponentDemandLineId;
END
GO

/* ---- 5. huy yeu cau (chi khi chua cap dong nao) ---- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Cancel', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Cancel;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentRequest_Cancel
    @SiteCode nvarchar(30),
    @ComponentRequestId bigint,
    @CancelledBy nvarchar(100),
    @Reason nvarchar(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 54120, 'Ly do huy la bat buoc.', 1;
    IF NULLIF(LTRIM(RTRIM(@CancelledBy)), N'') IS NULL THROW 54121, 'CancelledBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16);
        SELECT @Status = Status FROM MES.FVN_ComponentRequest WITH (UPDLOCK, HOLDLOCK) WHERE ComponentRequestId = @ComponentRequestId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 54122, 'Khong tim thay yeu cau linh kien.', 1;
        IF @Status <> 'REQUESTED' THROW 54123, 'Chi huy duoc yeu cau chua cap linh kien nao (trang thai REQUESTED).', 1;
        UPDATE MES.FVN_ComponentRequest
        SET Status = 'CANCELLED', ClosedAtUtc = SYSUTCDATETIME(), CancelReason = LEFT(LTRIM(RTRIM(@Reason)) + N' (' + LTRIM(RTRIM(@CancelledBy)) + N')', 500)
        WHERE ComponentRequestId = @ComponentRequestId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---- 6. khi kho xuat PART -> WIP: tru so luong da cap vao cac dong yeu cau mo (FIFO) ---- */
IF OBJECT_ID(N'MES.tr_FVN_ComponentIssueLine_AllocateRequest', N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ComponentIssueLine_AllocateRequest;
GO
CREATE TRIGGER MES.tr_FVN_ComponentIssueLine_AllocateRequest
ON MES.FVN_ComponentIssueLine
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Touched TABLE (ComponentRequestId bigint);
    /* copy of the trigger's inserted table: the UPDATE below has its own OUTPUT inserted pseudo-table */
    DECLARE @Qty TABLE (ComponentDemandLineId bigint PRIMARY KEY, Total decimal(19,6) NOT NULL);
    INSERT @Qty (ComponentDemandLineId, Total)
    SELECT ComponentDemandLineId, SUM(Quantity) FROM inserted GROUP BY ComponentDemandLineId;

    ;WITH OpenLines AS (
        SELECT rl.ComponentRequestLineId, rl.ComponentRequestId, rl.ComponentDemandLineId,
               rl.RequestedQty - rl.IssuedQty AS OpenQty, q.Total,
               SUM(rl.RequestedQty - rl.IssuedQty) OVER (PARTITION BY rl.ComponentDemandLineId
                    ORDER BY rl.ComponentRequestLineId ROWS UNBOUNDED PRECEDING) AS Running
        FROM MES.FVN_ComponentRequestLine rl
        JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN ('REQUESTED','PARTIAL')
        JOIN @Qty q ON q.ComponentDemandLineId = rl.ComponentDemandLineId
        WHERE rl.RequestedQty > rl.IssuedQty
    ), Alloc AS (
        SELECT ComponentRequestLineId,
               CASE WHEN Total - (Running - OpenQty) <= 0 THEN 0
                    WHEN Total - (Running - OpenQty) >= OpenQty THEN OpenQty
                    ELSE Total - (Running - OpenQty) END AS AllocQty
        FROM OpenLines
    )
    UPDATE rl SET IssuedQty = rl.IssuedQty + a.AllocQty
    OUTPUT inserted.ComponentRequestId INTO @Touched (ComponentRequestId)
    FROM MES.FVN_ComponentRequestLine rl
    JOIN Alloc a ON a.ComponentRequestLineId = rl.ComponentRequestLineId
    WHERE a.AllocQty > 0;

    UPDATE r
    SET Status = CASE WHEN x.OpenLines = 0 THEN 'ISSUED' ELSE 'PARTIAL' END,
        ClosedAtUtc = CASE WHEN x.OpenLines = 0 THEN SYSUTCDATETIME() ELSE NULL END
    FROM MES.FVN_ComponentRequest r
    CROSS APPLY (SELECT COUNT(*) AS OpenLines FROM MES.FVN_ComponentRequestLine rl
                 WHERE rl.ComponentRequestId = r.ComponentRequestId AND rl.RequestedQty > rl.IssuedQty) x
    WHERE r.ComponentRequestId IN (SELECT ComponentRequestId FROM @Touched);
END
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('183', N'Component request (Request linh kien): san xuat yeu cau, kho cap PART->WIP tu dong tru yeu cau');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183';
GO
