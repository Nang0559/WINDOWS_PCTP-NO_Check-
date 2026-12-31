/* 448 - Console linh kiện NG: tự sinh mã phiếu, lookup cho 4 nhánh, bổ sung guard. Sau 193, 300, 377.
   Không sửa dữ liệu cũ. Định nghĩa cũ của 5 thủ tục được lưu vào MES.FVN_Backup448 (Rollback/448_ROLLBACK.sql). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 70000,N'Migration 448 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='448') THROW 70001,N'Migration 448 đã chạy.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('193','300','377'))<>3
    THROW 70002,N'Thiếu migration tiền đề 193/300/377.',1;
GO
IF OBJECT_ID(N'MES.FVN_Backup448',N'U') IS NULL
    CREATE TABLE MES.FVN_Backup448(ObjectName nvarchar(300) NOT NULL PRIMARY KEY, DefinitionBefore nvarchar(max) NOT NULL);
INSERT MES.FVN_Backup448(ObjectName,DefinitionBefore)
SELECT v.n, OBJECT_DEFINITION(OBJECT_ID(v.n))
FROM (VALUES(N'MES.usp_FVN_ComponentNgReturn_Open'),(N'MES.usp_FVN_ComponentNgReturn_ReceiveWip'),
            (N'MES.usp_FVN_ComponentNgReturn_ScrapConsumed'),(N'MES.usp_FVN_ComponentNgReturn_Dispose'),
            (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit')) v(n)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_Backup448 b WHERE b.ObjectName=v.n);
GO

/* ---------- Open: @DefectTicketNo NULL => hệ thống tự sinh (= NgReturnNo) ---------- */
ALTER PROCEDURE MES.usp_FVN_ComponentNgReturn_Open
    @SiteCode nvarchar(30), @DefectTicketNo nvarchar(60) = NULL, @ProductionPlanLineId bigint = NULL,
    @ActorCode nvarchar(100), @Reason nvarchar(400) = NULL,
    @ProductionOrderId bigint = NULL, @ProductionLotId bigint = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @DefectTicketNo = NULLIF(LTRIM(RTRIM(@DefectTicketNo)), N'');
    SET @ActorCode = NULLIF(LTRIM(RTRIM(@ActorCode)), N'');
    IF @ActorCode IS NULL THROW 70010, 'Nguoi thao tac la bat buoc.', 1;
    IF @DefectTicketNo IS NULL AND @ProductionPlanLineId IS NULL AND @ProductionOrderId IS NULL AND @ProductionLotId IS NULL
        THROW 70011, 'Tao phieu moi phai gan voi dong ke hoach / lenh / LOT.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Id bigint, @No nvarchar(40), @LotOrder bigint, @Lock int, @Res nvarchar(200) = N'FVN_NG_OPEN:' + @SiteCode;
        EXEC @Lock = sp_getapplock @Resource = @Res, @LockMode = 'Exclusive', @LockTimeout = 10000;
        IF @Lock < 0 THROW 70012, 'He thong dang tao phieu khac, thu lai.', 1;

        IF @ProductionLotId IS NOT NULL
        BEGIN
            SELECT @LotOrder = ProductionOrderId FROM MES.FVN_ProductionLot WHERE ProductionLotId = @ProductionLotId AND SiteCode = @SiteCode;
            IF @@ROWCOUNT = 0 THROW 70013, 'LOT san xuat khong thuoc Site.', 1;
            IF @ProductionOrderId IS NOT NULL AND @LotOrder IS NOT NULL AND @LotOrder <> @ProductionOrderId
                THROW 70014, 'LOT khong thuoc lenh dang chon.', 1;
            SET @ProductionOrderId = ISNULL(@ProductionOrderId, @LotOrder);
        END;

        IF @DefectTicketNo IS NULL
            /* bấm lặp / gọi lại: dùng lại phiếu tự sinh còn rỗng của cùng người, cùng ngữ cảnh */
            SELECT TOP (1) @Id = h.NgReturnId, @No = h.NgReturnNo FROM MES.FVN_ComponentNgReturn h
            WHERE h.SiteCode = @SiteCode AND h.Status = 'OPEN' AND h.CreatedBy = @ActorCode AND h.DefectTicketNo = h.NgReturnNo
              AND ISNULL(h.ProductionPlanLineId, 0) = ISNULL(@ProductionPlanLineId, 0)
              AND ISNULL(h.ProductionOrderId, 0) = ISNULL(@ProductionOrderId, 0)
              AND ISNULL(h.ProductionLotId, 0) = ISNULL(@ProductionLotId, 0)
              AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentNgReturnLine l WHERE l.NgReturnId = h.NgReturnId)
              AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest r WHERE r.NgReturnId = h.NgReturnId)
            ORDER BY h.NgReturnId DESC;
        ELSE IF EXISTS (SELECT 1 FROM MES.FVN_ComponentNgReturn WHERE SiteCode = @SiteCode AND DefectTicketNo = @DefectTicketNo AND Status <> 'CANCELLED')
            THROW 59811, 'Phieu xu ly bat thuong nay da co phieu NG linh kien.', 1;

        IF @Id IS NULL
        BEGIN
            INSERT MES.FVN_ComponentNgReturn (NgReturnNo, SiteCode, DefectTicketNo, ProductionPlanLineId, ProductionOrderId, ProductionLotId, Reason, CreatedBy)
            VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @SiteCode, ISNULL(@DefectTicketNo, N'TMP'), @ProductionPlanLineId,
                    @ProductionOrderId, @ProductionLotId, @Reason, @ActorCode);
            SET @Id = SCOPE_IDENTITY();
            SET @No = N'NG' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @Id), CASE WHEN @Id > 99999 THEN LEN(@Id) ELSE 5 END);
            UPDATE MES.FVN_ComponentNgReturn SET NgReturnNo = @No, DefectTicketNo = ISNULL(@DefectTicketNo, @No) WHERE NgReturnId = @Id;
        END;
        COMMIT;
        SELECT @Id AS NgReturnId, @No AS NgReturnNo, ISNULL(@DefectTicketNo, @No) AS DefectTicketNo;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

ALTER PROCEDURE MES.usp_FVN_ComponentNgReturn_ReceiveWip
    @SiteCode nvarchar(30), @NgReturnId bigint, @HandlingUnitQrPayload nvarchar(850), @Quantity decimal(19,6),
    @FromSlotId int, @QuarantineSlotId int, @ActorCode nvarchar(100), @IdempotencyKey nvarchar(160)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 59820, 'So luong duong, idempotency key va nguoi thao tac la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @NgNo nvarchar(40), @HuId bigint, @PartNo nvarchar(100), @LotId bigint,
                @WipRemaining decimal(19,6), @Packed decimal(19,6), @FromArea varchar(30), @ToArea varchar(30), @TxnId bigint, @LineId bigint,
                @Key nvarchar(180) = N'NGRET:' + @IdempotencyKey;

        SELECT @Status = Status, @NgNo = NgReturnNo FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK)
        WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 59821, 'Khong tim thay phieu NG linh kien.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key)
        BEGIN
            SELECT NgReturnLineId, InventoryTransactionId, Quantity FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key;
            COMMIT; RETURN;
        END;
        IF @Status IN ('DISPOSED','CANCELLED') THROW 59822, 'Phieu NG da dong hoac da huy.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest WHERE NgReturnId = @NgReturnId AND RequestType = 'REPLACEMENT' AND Status <> 'CANCELLED')
            THROW 70020, 'Phieu da co yeu cau giao bu; hay tao phieu NG moi cho hang NG phat sinh them.', 1;

        SELECT @HuId = h.HandlingUnitId, @PartNo = c.PartNo, @LotId = c.MaterialLotId
        FROM MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
        WHERE h.SiteCode = @SiteCode AND h.QrPayload = @HandlingUnitQrPayload AND h.HandlingUnitStatus = 'SEALED';
        IF @HuId IS NULL THROW 59823, 'Thung khong ton tai, khac Site hoac chua SEALED.', 1;

        SELECT @WipRemaining = WipRemainingQty, @Packed = PackedQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId = @HuId;
        IF @Quantity > ISNULL(@WipRemaining, 0) THROW 59824, 'So luong NG vuot so luong con lai cua thung tai WIP.', 1;
        IF @Quantity <> @Packed THROW 70021, 'Chi tra NG nguyen thung dang o WIP (rule migration 300); tra mot phan phai tach thung truoc.', 1;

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

/* Scrap truy vết: thêm idempotency (lưu ở bảng riêng), khớp lệnh/LOT, chặn sau khi đã tạo giao bù. */
IF OBJECT_ID(N'MES.FVN_ComponentNgScrapKey',N'U') IS NULL
    CREATE TABLE MES.FVN_ComponentNgScrapKey(IdempotencyKey nvarchar(160) NOT NULL PRIMARY KEY, NgReturnLineId bigint NOT NULL);
GO
ALTER PROCEDURE MES.usp_FVN_ComponentNgReturn_ScrapConsumed
    @SiteCode nvarchar(30), @NgReturnId bigint, @ConsumeEventId bigint, @Quantity decimal(19,6),
    @ActorCode nvarchar(100), @Reason nvarchar(400), @IdempotencyKey nvarchar(160)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL
        THROW 59830, 'So luong duong, nguoi thao tac, ly do va idempotency key la bat buoc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(16), @NgOrder bigint, @NgLot bigint, @NgPlanLine bigint, @HuId bigint, @PartNo nvarchar(100), @LotId bigint,
                @EvQty decimal(19,6), @ProdLotId bigint, @ExecId bigint, @Done decimal(19,6), @LineId bigint;
        SELECT @Status = Status, @NgOrder = ProductionOrderId, @NgLot = ProductionLotId, @NgPlanLine = ProductionPlanLineId
        FROM MES.FVN_ComponentNgReturn WITH (UPDLOCK, HOLDLOCK) WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
        IF @Status IS NULL THROW 59831, 'Khong tim thay phieu NG linh kien.', 1;
        SELECT @LineId = NgReturnLineId FROM MES.FVN_ComponentNgScrapKey WITH (UPDLOCK, HOLDLOCK) WHERE IdempotencyKey = @IdempotencyKey;
        IF @LineId IS NOT NULL
        BEGIN
            SELECT NgReturnLineId, ProductionLotId AS AffectedProductionLotId, MaterialLotId FROM MES.FVN_ComponentNgReturnLine WHERE NgReturnLineId = @LineId;
            COMMIT; RETURN;
        END;
        IF @Status IN ('DISPOSED','CANCELLED') THROW 59832, 'Phieu NG da dong hoac da huy.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest WHERE NgReturnId = @NgReturnId AND RequestType = 'REPLACEMENT' AND Status <> 'CANCELLED')
            THROW 70020, 'Phieu da co yeu cau giao bu; hay tao phieu NG moi cho hang NG phat sinh them.', 1;

        SELECT @HuId = e.HandlingUnitId, @PartNo = e.PartNo, @LotId = e.MaterialLotId, @EvQty = e.Quantity,
               @ProdLotId = e.ProductionLotId, @ExecId = e.MaterialExecutionEventId
        FROM MES.FVN_HandlingUnitMaterialEvent e WITH (UPDLOCK, HOLDLOCK)
        WHERE e.HandlingUnitMaterialEventId = @ConsumeEventId AND e.SiteCode = @SiteCode AND e.EventType = 'CONSUME_FROM_WIP';
        IF @HuId IS NULL THROW 59833, 'Khong tim thay su kien tieu hao (CONSUME_FROM_WIP) trong Site nay.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionLot pl
                       LEFT JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = pl.ProductionOrderId
                       WHERE pl.ProductionLotId = @ProdLotId
                         AND (@NgLot IS NULL OR pl.ProductionLotId = @NgLot)
                         AND (@NgLot IS NOT NULL OR @NgOrder IS NULL OR pl.ProductionOrderId = @NgOrder)
                         AND (@NgLot IS NOT NULL OR @NgOrder IS NOT NULL OR @NgPlanLine IS NULL OR o.ProductionPlanLineId = @NgPlanLine))
            THROW 70022, 'Lan tieu hao khong thuoc lenh / LOT cua phieu NG.', 1;

        SELECT @Done = ISNULL(SUM(Quantity), 0) FROM MES.FVN_ComponentNgReturnLine WITH (UPDLOCK, HOLDLOCK) WHERE ConsumeEventId = @ConsumeEventId;
        IF @Quantity > @EvQty - @Done THROW 59834, 'So luong NG vuot so luong con co the scrap cua su kien tieu hao nay.', 1;

        INSERT MES.FVN_ComponentNgReturnLine
            (NgReturnId, SourceType, HandlingUnitId, PartNo, MaterialLotId, Quantity, ConsumeEventId, ProductionLotId,
             MaterialExecutionEventId, Disposition, DispositionReason, DispositionBy, DispositionAtUtc, CreatedBy)
        VALUES (@NgReturnId, 'CONSUMED_TRACED', @HuId, @PartNo, @LotId, @Quantity, @ConsumeEventId, @ProdLotId,
                @ExecId, 'SCRAP', @Reason, @ActorCode, SYSUTCDATETIME(), @ActorCode);
        SET @LineId = SCOPE_IDENTITY();
        INSERT MES.FVN_ComponentNgScrapKey (IdempotencyKey, NgReturnLineId) VALUES (@IdempotencyKey, @LineId);
        COMMIT;
        SELECT @LineId AS NgReturnLineId, @ProdLotId AS AffectedProductionLotId, @LotId AS MaterialLotId;
    END TRY
    BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; THROW; END CATCH
END
GO

/* Dispose & Replacement issue: vá trên định nghĩa đang chạy, lệch mốc thì dừng. */
DECLARE @d nvarchar(max), @p int, @anchor nvarchar(200), @add nvarchar(max), @i int = 1, @proc nvarchar(200);
WHILE @i <= 2
BEGIN
    SET @proc = CASE @i WHEN 1 THEN N'MES.usp_FVN_ComponentNgReturn_Dispose' ELSE N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit' END;
    SET @d = OBJECT_DEFINITION(OBJECT_ID(@proc));
    IF @i = 1
    BEGIN
        SET @anchor = N'IF @Cur IS NOT NULL THROW 59844';
        /* phát lại cùng key trả kết quả cũ; không RELEASE khi đã tạo giao bù (tránh cấp thừa) */
        SET @add = N'IF @Cur IS NOT NULL AND EXISTS (SELECT 1 FROM MES.FVN_ComponentNgReturnLine l JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId = l.DispositionTransactionId WHERE l.NgReturnLineId = @NgReturnLineId AND t.IdempotencyKey = @Key)
        BEGIN SELECT @NgReturnLineId AS NgReturnLineId, @Cur AS Disposition, CAST(NULL AS bigint) AS InventoryTransactionId; COMMIT; RETURN; END;
        IF @Disposition = ''RELEASE'' AND EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest WHERE NgReturnId = @NgId AND RequestType = ''REPLACEMENT'' AND Status <> ''CANCELLED'')
            THROW 70023, ''Phieu da co yeu cau giao bu; khong the RELEASE dong da tinh giao bu.'', 1;
        ';
    END
    ELSE
    BEGIN
        SET @anchor = N'IF @Status NOT IN (''REQUESTED'',''PARTIAL'') THROW 59862';
        SET @add = N'IF @Status = ''ISSUED'' AND EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key)
        BEGIN SELECT ComponentRequestLineId, InventoryTransactionId, Quantity FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey = @Key; COMMIT; RETURN; END;
        ';
    END;
    SET @p = CHARINDEX(@anchor, @d);
    IF @p = 0 THROW 70030, N'Định nghĩa Dispose / IssueHandlingUnit khác bản 192+377; cần vá tay.', 1;
    SET @d = STUFF(@d, @p, 0, @add);
    SET @p = CHARINDEX(N'CREATE PROC', @d);
    IF @p = 0 THROW 70031, N'Không tìm thấy CREATE PROCEDURE.', 1;
    SET @d = STUFF(@d, @p, 6, N'ALTER');
    EXEC sys.sp_executesql @d;
    SET @i += 1;
END
GO

/* ---------- Lookup chỉ đọc ---------- */
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_ResolveCarton @SiteCode nvarchar(30), @Code nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId, b.ContainerCode, b.QrPayload, b.PartNo, b.LotNo, b.PackedQty, b.WipRemainingQty,
           b.PartNotIssuedQty, b.ConsumedQty, b.HandlingUnitStatus
    FROM MES.vw_FVN_HandlingUnitWipBalance b
    WHERE b.SiteCode = @SiteCode AND (b.QrPayload = @Code OR b.ContainerCode = @Code);

    SELECT e.ToSlotId AS SlotId
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitMaterialEvent e ON e.HandlingUnitId = h.HandlingUnitId
    WHERE h.SiteCode = @SiteCode AND (h.QrPayload = @Code OR h.ContainerCode = @Code)
      AND e.EventType IN ('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP')
    ORDER BY e.HandlingUnitMaterialEventId DESC;
END
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_SlotLookup @SiteCode nvarchar(30), @AreaCode varchar(30), @PartNo nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT s.SlotId, w.Name AS Kho, r.RackName AS Ke, s.SlotNumber AS Slot, sm.LocationNo AS Location, ISNULL(q.Qty, 0) AS TonPartTaiLocation,
           CONCAT(w.Name, N' / ', r.RackName, N' / Slot ', s.SlotNumber, N' / ', sm.LocationNo) AS SlotDisplay
    FROM dbo.FVN_Slot s
    JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId AND r.IsActive = 1
    JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId AND w.IsActive = 1
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode = s.SiteCode AND sm.SlotId = s.SlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = sm.SiteCode AND la.LocationNo = sm.LocationNo AND la.AreaCount = 1 AND la.AreaCode = @AreaCode
    OUTER APPLY (SELECT SUM(b.OnHandQty) AS Qty FROM MES.FVN_InventoryBalance b
                 WHERE b.SiteCode = s.SiteCode AND b.LocationNo = sm.LocationNo AND b.PartNo = @PartNo) q
    WHERE s.SiteCode = @SiteCode AND s.IsActive = 1
    ORDER BY CASE WHEN q.Qty > 0 THEN 0 ELSE 1 END, w.Name, r.RackName, s.SlotNumber;
END
GO
CREATE PROCEDURE MES.usp_FVN_ComponentNgReturn_ConsumeLookup @SiteCode nvarchar(30), @NgReturnId bigint
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Order bigint, @Lot bigint, @Line bigint;
    SELECT @Order = ProductionOrderId, @Lot = ProductionLotId, @Line = ProductionPlanLineId
    FROM MES.FVN_ComponentNgReturn WHERE NgReturnId = @NgReturnId AND SiteCode = @SiteCode;
    IF @@ROWCOUNT = 0 THROW 59831, 'Khong tim thay phieu NG linh kien.', 1;
    SELECT TOP (500) e.HandlingUnitMaterialEventId AS ConsumeEventId, h.ContainerCode AS MaTem, e.PartNo, ml.LotNo,
           DATEADD(HOUR, 7, e.EventAtUtc) AS NgayTieuHao_VN, e.Quantity AS DaDung, x.Qty AS DaScrap, e.Quantity - x.Qty AS ConLai,
           e.ProductionLotId,
           CONCAT(h.ContainerCode, N' | ', e.PartNo, N' | còn ', CONVERT(decimal(19,3), e.Quantity - x.Qty), N' | #', e.HandlingUnitMaterialEventId) AS Display
    FROM MES.FVN_HandlingUnitMaterialEvent e
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = e.HandlingUnitId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = e.MaterialLotId
    JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId = e.ProductionLotId
    LEFT JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = pl.ProductionOrderId
    CROSS APPLY (SELECT ISNULL(SUM(Quantity), 0) AS Qty FROM MES.FVN_ComponentNgReturnLine WHERE ConsumeEventId = e.HandlingUnitMaterialEventId) x
    WHERE e.SiteCode = @SiteCode AND e.EventType = 'CONSUME_FROM_WIP' AND e.Quantity > x.Qty
      AND (@Lot IS NULL OR pl.ProductionLotId = @Lot)
      AND (@Lot IS NOT NULL OR @Order IS NULL OR pl.ProductionOrderId = @Order)
      AND (@Lot IS NOT NULL OR @Order IS NOT NULL OR @Line IS NULL OR o.ProductionPlanLineId = @Line)
    ORDER BY e.HandlingUnitMaterialEventId DESC;
END
GO
CREATE PROCEDURE MES.usp_FVN_ComponentReplacement_Lookup @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.ComponentRequestId, r.RequestNo, r.Status, ng.NgReturnNo, ng.DefectTicketNo, t.Requested AS YeuCau, t.Issued AS DaCap,
           STUFF((SELECT N', ' + l.ComponentPartNo FROM MES.FVN_ComponentRequestLine l WHERE l.ComponentRequestId = r.ComponentRequestId
                  ORDER BY l.ComponentPartNo FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'') AS LinhKien,
           CONCAT(r.RequestNo, N' | ', ng.NgReturnNo, N' | ', r.Status) AS Display
    FROM MES.FVN_ComponentRequest r
    JOIN MES.FVN_ComponentNgReturn ng ON ng.NgReturnId = r.NgReturnId
    CROSS APPLY (SELECT SUM(RequestedQty) AS Requested, SUM(IssuedQty) AS Issued FROM MES.FVN_ComponentRequestLine WHERE ComponentRequestId = r.ComponentRequestId) t
    WHERE r.SiteCode = @SiteCode AND r.RequestType = 'REPLACEMENT'
      AND (r.Status IN ('REQUESTED','PARTIAL') OR (r.Status = 'ISSUED' AND r.ReplacementConsumedAtUtc IS NULL))
    ORDER BY r.ComponentRequestId DESC;

    SELECT l.ComponentRequestId, l.ComponentPartNo, l.RequestedQty - l.IssuedQty AS OpenQty
    FROM MES.FVN_ComponentRequestLine l
    JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = l.ComponentRequestId
    WHERE r.SiteCode = @SiteCode AND r.RequestType = 'REPLACEMENT' AND r.Status IN ('REQUESTED','PARTIAL');
END
GO
INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
VALUES ('448', N'Component NG console: auto ticket number, lookups, double-submit and replacement guards');
GO
