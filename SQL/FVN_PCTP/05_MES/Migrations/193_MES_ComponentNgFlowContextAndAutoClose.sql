/*
 Migration 193: ho so NG linh kien gan voi LENH / LOT san xuat, danh sach NG theo ngu canh lenh (cho badge + console),
 va tu dong dong yeu cau giao bu khi thung giao bu da dung het tai WIP.

 Bo sung cho 192:
  1. MES.FVN_ComponentNgReturn: them ProductionOrderId, ProductionLotId (NULL, tuong thich nguoc).
  2. usp_FVN_ComponentNgReturn_Open: nhan them @ProductionOrderId, @ProductionLotId (mac dinh NULL).
  3. usp_FVN_ComponentNgReturn_ListByContext: phieu NG theo dong ke hoach / lenh (OpenOnly mac dinh 1).
  4. usp_FVN_ComponentNgReturn_Get: them LineCount, PendingLineCount, ReplacementConsumedAtUtc, ProductionOrderId, ProductionLotId.
  5. usp_FVN_ComponentReplacement_AutoCloseDepleted: dat ReplacementConsumedAtUtc khi moi thung REPLACEMENT_ISSUE da het WIP,
     roi refresh net => phan giao bu khong bi tru khoi net mai mai neu san xuat quen bam DONG REQUEST.
 Khong dual-write SlotLot/StockTP. Khong doi quyen.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59900, 'Migration 193 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192')
    THROW 59901, 'Migration 192 must be applied before 193.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '193')
    THROW 59902, 'Migration 193 was already applied.', 1;
GO

/* ===================== 1. Cot ngu canh lenh / LOT ===================== */
IF COL_LENGTH(N'MES.FVN_ComponentNgReturn', N'ProductionOrderId') IS NULL
    ALTER TABLE MES.FVN_ComponentNgReturn ADD ProductionOrderId bigint NULL;
IF COL_LENGTH(N'MES.FVN_ComponentNgReturn', N'ProductionLotId') IS NULL
    ALTER TABLE MES.FVN_ComponentNgReturn ADD ProductionLotId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOrder', N'ProductionOrderId') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentNgReturn_Order')
    ALTER TABLE MES.FVN_ComponentNgReturn ADD CONSTRAINT FK_FVN_ComponentNgReturn_Order
        FOREIGN KEY (ProductionOrderId) REFERENCES MES.FVN_ProductionOrder(ProductionOrderId);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ComponentNgReturn_Lot')
    ALTER TABLE MES.FVN_ComponentNgReturn ADD CONSTRAINT FK_FVN_ComponentNgReturn_Lot
        FOREIGN KEY (ProductionLotId) REFERENCES MES.FVN_ProductionLot(ProductionLotId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_ComponentNgReturn_Context' AND object_id = OBJECT_ID(N'MES.FVN_ComponentNgReturn'))
    CREATE INDEX IX_FVN_ComponentNgReturn_Context ON MES.FVN_ComponentNgReturn (SiteCode, ProductionPlanLineId, ProductionOrderId)
        INCLUDE (Status, DefectTicketNo, NgReturnNo);
GO

/* ===================== 2. Open: nhan them lenh / LOT ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_Open', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_Open;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_Open
    @SiteCode nvarchar(30), @DefectTicketNo nvarchar(60), @ProductionPlanLineId bigint = NULL,
    @ActorCode nvarchar(100), @Reason nvarchar(400) = NULL,
    @ProductionOrderId bigint = NULL, @ProductionLotId bigint = NULL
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
        INSERT MES.FVN_ComponentNgReturn (NgReturnNo, SiteCode, DefectTicketNo, ProductionPlanLineId, ProductionOrderId, ProductionLotId, Reason, CreatedBy)
        VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @SiteCode, LTRIM(RTRIM(@DefectTicketNo)), @ProductionPlanLineId,
                @ProductionOrderId, @ProductionLotId, @Reason, LTRIM(RTRIM(@ActorCode)));
        SET @Id = SCOPE_IDENTITY();
        SET @No = N'NG' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @Id), 5);
        UPDATE MES.FVN_ComponentNgReturn SET NgReturnNo = @No WHERE NgReturnId = @Id;
        COMMIT;
        SELECT @Id AS NgReturnId, @No AS NgReturnNo;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* ===================== 3. Danh sach NG theo ngu canh ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_ListByContext', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_ListByContext;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_ListByContext
    @SiteCode nvarchar(30), @ProductionPlanLineId bigint = NULL, @ProductionOrderId bigint = NULL, @OpenOnly bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.NgReturnId, h.NgReturnNo, h.DefectTicketNo, h.Status AS NgStatus, h.ProductionPlanLineId, h.ProductionOrderId,
           h.ProductionLotId, h.Reason, h.CreatedAtUtc, c.LineCount, c.PendingLineCount,
           r.ComponentRequestId, r.RequestNo AS ReplacementRequestNo, r.Status AS ReplacementStatus, r.ReplacementConsumedAtUtc
    FROM MES.FVN_ComponentNgReturn h
    LEFT JOIN MES.FVN_ComponentRequest r ON r.NgReturnId = h.NgReturnId AND r.RequestType = 'REPLACEMENT' AND r.Status <> 'CANCELLED'
    OUTER APPLY (SELECT COUNT(*) AS LineCount,
                        ISNULL(SUM(CASE WHEN l.SourceType = 'WIP_UNCONSUMED' AND l.Disposition IS NULL THEN 1 ELSE 0 END), 0) AS PendingLineCount
                 FROM MES.FVN_ComponentNgReturnLine l WHERE l.NgReturnId = h.NgReturnId) c
    WHERE h.SiteCode = @SiteCode AND h.Status <> 'CANCELLED'
      AND (   (@ProductionPlanLineId IS NULL AND @ProductionOrderId IS NULL)
           OR (@ProductionPlanLineId IS NOT NULL AND h.ProductionPlanLineId = @ProductionPlanLineId)
           OR (@ProductionOrderId IS NOT NULL AND h.ProductionOrderId = @ProductionOrderId))
      AND (ISNULL(@OpenOnly, 1) = 0
           OR c.PendingLineCount > 0 OR c.LineCount = 0
           OR (r.ComponentRequestId IS NOT NULL AND r.Status <> 'ISSUED'))
    ORDER BY h.CreatedAtUtc DESC, h.NgReturnId DESC;
END
GO

/* ===================== 4. Get: them dem dong + ngu canh ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentNgReturn_Get', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_Get;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_Get @SiteCode nvarchar(30), @DefectTicketNo nvarchar(60)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.NgReturnId, h.NgReturnNo, h.DefectTicketNo, h.Status AS NgStatus, h.ProductionPlanLineId,
           h.ProductionOrderId, h.ProductionLotId,
           r.ComponentRequestId, r.RequestNo AS ReplacementRequestNo, r.Status AS ReplacementStatus, r.ReplacementConsumedAtUtc,
           c.LineCount, c.PendingLineCount
    FROM MES.FVN_ComponentNgReturn h
    LEFT JOIN MES.FVN_ComponentRequest r ON r.NgReturnId = h.NgReturnId AND r.RequestType = 'REPLACEMENT' AND r.Status <> 'CANCELLED'
    OUTER APPLY (SELECT COUNT(*) AS LineCount,
                        ISNULL(SUM(CASE WHEN l.SourceType = 'WIP_UNCONSUMED' AND l.Disposition IS NULL THEN 1 ELSE 0 END), 0) AS PendingLineCount
                 FROM MES.FVN_ComponentNgReturnLine l WHERE l.NgReturnId = h.NgReturnId) c
    WHERE h.SiteCode = @SiteCode AND h.DefectTicketNo = @DefectTicketNo AND h.Status <> 'CANCELLED';

    SELECT l.NgReturnLineId, l.SourceType, l.PartNo, ml.LotNo, l.Quantity, l.Disposition, l.ProductionLotId, l.ReceiveTransactionId, l.DispositionTransactionId
    FROM MES.FVN_ComponentNgReturnLine l
    JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = l.MaterialLotId
    WHERE h.SiteCode = @SiteCode AND h.DefectTicketNo = @DefectTicketNo AND h.Status <> 'CANCELLED'
    ORDER BY l.NgReturnLineId;
END
GO

/* ===================== 5. Tu dong dong yeu cau giao bu da dung het ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentReplacement_AutoCloseDepleted', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentReplacement_AutoCloseDepleted;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentReplacement_AutoCloseDepleted @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Closed TABLE (ComponentRequestId bigint PRIMARY KEY, ProductionPlanLineId bigint NULL);

        /* Yeu cau ISSUED chua dong, da co it nhat 1 su kien REPLACEMENT_ISSUE, va KHONG con thung nao con WIP. */
        UPDATE r SET ReplacementConsumedAtUtc = SYSUTCDATETIME()
        OUTPUT inserted.ComponentRequestId, inserted.ProductionPlanLineId INTO @Closed
        FROM MES.FVN_ComponentRequest r
        WHERE r.SiteCode = @SiteCode AND r.RequestType = 'REPLACEMENT' AND r.Status = 'ISSUED' AND r.ReplacementConsumedAtUtc IS NULL
          AND EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e
                      JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestLineId = e.ComponentRequestLineId
                      WHERE rl.ComponentRequestId = r.ComponentRequestId AND e.EventType = 'REPLACEMENT_ISSUE')
          AND NOT EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e
                          JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestLineId = e.ComponentRequestLineId
                          JOIN MES.vw_FVN_HandlingUnitWipBalance wb ON wb.HandlingUnitId = e.HandlingUnitId
                          WHERE rl.ComponentRequestId = r.ComponentRequestId AND e.EventType = 'REPLACEMENT_ISSUE'
                            AND wb.WipRemainingQty > 0);

        DECLARE @ClosedCount int = (SELECT COUNT(*) FROM @Closed), @Line bigint;
        WHILE EXISTS (SELECT 1 FROM @Closed WHERE ProductionPlanLineId IS NOT NULL)
        BEGIN
            SELECT TOP (1) @Line = ProductionPlanLineId FROM @Closed WHERE ProductionPlanLineId IS NOT NULL;
            EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ProductionPlanLineId = @Line;
            DELETE FROM @Closed WHERE ProductionPlanLineId = @Line;
        END
        COMMIT;
        SELECT @ClosedCount AS ClosedCount;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
VALUES ('193', N'Component NG flow context (order/lot), open NG list by context, auto-close depleted replacement requests');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '193';
GO
