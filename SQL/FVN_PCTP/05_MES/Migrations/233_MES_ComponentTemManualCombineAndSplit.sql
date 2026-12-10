/*
 Migration 233: linh kiện - GHÉP LOT THỦ CÔNG (đọc 2/3... LOT) và TÁCH TEM 2/3 (tương tự màn hình Giao hàng).

 1. Ghép LOT thủ công (khác LOT, cùng PartNo)
    - MES.FVN_ComponentLotCombine / MES.FVN_ComponentLotCombineLine: một "tem ghép" = danh sách thùng (HandlingUnit) + số lượng lấy
      từ mỗi thùng, mỗi LOT (MaterialLotId) một lần. QR tem ghép: FVNG|<ComponentLotCombineId> (cột tính toán, duy nhất).
    - Tem ghép KHÔNG chuyển kho, KHÔNG đổi HandlingUnit, KHÔNG tạo LOT ghép: chỉ là chứng từ giữ chỗ để in tem + quét một lần ở
      màn hình "Xuất linh kiện sản xuất" (mỗi dòng vẫn xuất bằng usp_FVN_ComponentIssue_PostHandlingUnit theo từng thùng).
    - usp_FVN_ComponentLotCombine_Create / _Get / _Void / _MarkIssued.
      Create kiểm tra: 2..10 thùng khác nhau, cùng Site + PartNo, khác MaterialLotId, thùng SEALED chưa giao,
      SL lấy <= SL còn tại PART của thùng trừ phần đã giữ bởi tem ghép OPEN khác, tổng SL theo LOT <= tồn khả dụng của LOT tại PART.
 2. Tách tem 2/3 phần
    - usp_FVN_ComponentHU_SplitMulti: một thùng nguyên vẹn tại PART tách thành N phần (2..10) có tổng = SL thùng.
      Thùng gốc giữ phần 1; mỗi phần còn lại là MỘT thao tác SPLIT chuẩn của migration 226 (header + SOURCE/TARGET + SPLIT_OUT/SPLIT_IN),
      tất cả trong một giao dịch. Không ghi FVN_InventoryTransaction. Khóa idempotency của phần n = @IdempotencyKey + ':' + n.
    - Thùng đang nằm trong tem ghép OPEN không được tách (hủy tem ghép trước).
 3. usp_FVN_ComponentHU_LabelData: dữ liệu tem thùng (cùng cột với usp_FVN_ComponentPO_LabelData) theo danh sách QR thùng,
    dùng để in tem con sau khi tách và in lại tem gốc.

 Apply after 232. SQL Server 2016 compatible. Re-runnable (tables guarded, procedures re-created).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61400, 'Migration 233 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '232')
    THROW 61401, 'Migration 232 must be applied before 233.', 1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge', N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLot', N'U') IS NULL
    THROW 61402, 'Split/merge lineage (226), carton balance view or FVN_ComponentLot is missing.', 1;
GO

/* ==================== 1. Tem ghép LOT linh kiện ==================== */
IF OBJECT_ID(N'MES.FVN_ComponentLotCombine', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ComponentLotCombine
    (
        ComponentLotCombineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentLotCombine PRIMARY KEY,
        SiteCode        nvarchar(30)   NOT NULL,
        PartNo          nvarchar(100)  NOT NULL,
        CombineNo       AS CONVERT(nvarchar(20), N'GL' + RIGHT(N'00000000' + CONVERT(nvarchar(20), ComponentLotCombineId), 8)) PERSISTED,
        QrPayload       AS CONVERT(nvarchar(40), N'FVNG|' + CONVERT(nvarchar(20), ComponentLotCombineId)) PERSISTED,
        TotalQty        decimal(19,6)  NOT NULL,
        LotCount        int            NOT NULL,
        LotChain        nvarchar(1000) NOT NULL,
        Status          varchar(8)     NOT NULL CONSTRAINT DF_FVN_ComponentLotCombine_Status DEFAULT('OPEN'),
        IdempotencyKey  nvarchar(180)  NOT NULL,
        CreatedBy       nvarchar(128)  NOT NULL,
        CreatedAtUtc    datetime2(3)   NOT NULL CONSTRAINT DF_FVN_ComponentLotCombine_At DEFAULT(SYSUTCDATETIME()),
        IssueNo         nvarchar(80)   NULL,
        ClosedBy        nvarchar(128)  NULL,
        ClosedAtUtc     datetime2(3)   NULL,
        VoidReason      nvarchar(400)  NULL,
        CONSTRAINT UQ_FVN_ComponentLotCombine_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT CK_FVN_ComponentLotCombine_Status CHECK(Status IN('OPEN','ISSUED','VOID')),
        CONSTRAINT CK_FVN_ComponentLotCombine_Qty CHECK(TotalQty > 0 AND LotCount BETWEEN 2 AND 10),
        CONSTRAINT CK_FVN_ComponentLotCombine_Close CHECK(
              (Status = 'OPEN'   AND ClosedAtUtc IS NULL)
           OR (Status = 'ISSUED' AND ClosedAtUtc IS NOT NULL AND IssueNo IS NOT NULL)
           OR (Status = 'VOID'   AND ClosedAtUtc IS NOT NULL AND VoidReason IS NOT NULL)),
        CONSTRAINT FK_FVN_ComponentLotCombine_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
    CREATE UNIQUE INDEX UX_FVN_ComponentLotCombine_Qr ON MES.FVN_ComponentLotCombine(QrPayload);
    CREATE INDEX IX_FVN_ComponentLotCombine_Open ON MES.FVN_ComponentLotCombine(SiteCode, PartNo, Status);
END;
GO
IF OBJECT_ID(N'MES.FVN_ComponentLotCombineLine', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ComponentLotCombineLine
    (
        ComponentLotCombineLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentLotCombineLine PRIMARY KEY,
        ComponentLotCombineId bigint NOT NULL,
        LineSeq               int NOT NULL,
        HandlingUnitId        bigint NOT NULL,
        HandlingUnitQrPayload nvarchar(120) NOT NULL,
        MaterialLotId         bigint NOT NULL,
        LotNo                 nvarchar(120) NOT NULL,
        Quantity              decimal(19,6) NOT NULL,
        CONSTRAINT UQ_FVN_ComponentLotCombineLine_Seq UNIQUE(ComponentLotCombineId, LineSeq),
        CONSTRAINT UQ_FVN_ComponentLotCombineLine_HU UNIQUE(ComponentLotCombineId, HandlingUnitId),
        CONSTRAINT UQ_FVN_ComponentLotCombineLine_Lot UNIQUE(ComponentLotCombineId, MaterialLotId),
        CONSTRAINT CK_FVN_ComponentLotCombineLine_Qty CHECK(Quantity > 0),
        CONSTRAINT FK_FVN_ComponentLotCombineLine_Header FOREIGN KEY(ComponentLotCombineId) REFERENCES MES.FVN_ComponentLotCombine(ComponentLotCombineId),
        CONSTRAINT FK_FVN_ComponentLotCombineLine_HU FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_ComponentLotCombineLine_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId)
    );
    CREATE INDEX IX_FVN_ComponentLotCombineLine_HU ON MES.FVN_ComponentLotCombineLine(HandlingUnitId)
        INCLUDE(ComponentLotCombineId, Quantity);
END;
GO
IF OBJECT_ID(N'MES.tr_FVN_ComponentLotCombineLine_Immutable', N'TR') IS NULL
EXEC(N'CREATE TRIGGER MES.tr_FVN_ComponentLotCombineLine_Immutable
ON MES.FVN_ComponentLotCombineLine AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM deleted)
        THROW 61403, N''Dòng tem ghép LOT linh kiện không được sửa / xóa; hãy hủy tem ghép và lập tem mới.'', 1;
END');
GO

/* ---- Đọc tem ghép (dùng cho in tem, quét tại màn hình xuất, và làm kết quả của _Create) ---- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Get', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Get;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLotCombine_Get
    @SiteCode nvarchar(30), @CombineQrPayload nvarchar(40)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @CombineQrPayload = LTRIM(RTRIM(ISNULL(@CombineQrPayload, N'')));
    IF @SiteCode = N'' OR @CombineQrPayload = N'' THROW 61404, 'Site and combine QR are required.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLotCombine WHERE SiteCode = @SiteCode AND QrPayload = @CombineQrPayload)
        THROW 61405, 'Tem ghép LOT linh kiện không tồn tại trong Site này.', 1;

    SELECT g.ComponentLotCombineId, g.CombineNo, g.QrPayload AS CombineQrPayload, g.Status, g.SiteCode, g.PartNo,
           g.TotalQty, g.LotCount, g.LotChain, g.CreatedBy, g.CreatedAtUtc, g.IssueNo,
           l.LineSeq, l.HandlingUnitId, l.HandlingUnitQrPayload, h.ContainerCode, l.MaterialLotId, l.LotNo, l.Quantity,
           ISNULL(b.PartNotIssuedQty, 0) AS PartNotIssuedQty, b.CartonMaterialState, h.HandlingUnitStatus,
           origin.PartDescription, origin.SupplierCode, origin.SupplierName,
           CASE WHEN g.Status <> 'OPEN' THEN g.Status
                WHEN h.HandlingUnitStatus <> 'SEALED' OR h.ShippedAtUtc IS NOT NULL THEN 'NOT_SEALED'
                WHEN ISNULL(b.PartNotIssuedQty, 0) < l.Quantity THEN 'NOT_ENOUGH'
                ELSE 'OK' END AS LineState
    FROM MES.FVN_ComponentLotCombine g
    JOIN MES.FVN_ComponentLotCombineLine l ON l.ComponentLotCombineId = g.ComponentLotCombineId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = l.HandlingUnitId
    LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId = l.HandlingUnitId AND b.MaterialLotId = l.MaterialLotId
    OUTER APPLY
    (
        SELECT TOP (1) pl.PartDescription, po.SupplierCode, po.SupplierNameSnapshot AS SupplierName
        FROM MES.FVN_ComponentLot cl
        JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId = cl.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pl.PurchaseOrderId
        WHERE cl.SiteCode = g.SiteCode AND cl.PartNo = g.PartNo AND cl.MaterialLotId = l.MaterialLotId
        ORDER BY CASE WHEN cl.QrPayload = l.HandlingUnitQrPayload THEN 0 ELSE 1 END, cl.ComponentLotId
    ) origin
    WHERE g.SiteCode = @SiteCode AND g.QrPayload = @CombineQrPayload
    ORDER BY l.LineSeq;
END;
GO

/* ---- Lập tem ghép. @LineList = "QR_thùng=SL;QR_thùng=SL;..." theo đúng thứ tự quét ---- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Create;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLotCombine_Create
    @SiteCode nvarchar(30), @LineList nvarchar(max), @ActorCode nvarchar(128), @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @LineList = NULLIF(LTRIM(RTRIM(@LineList)), N'');
    SET @ActorCode = NULLIF(LTRIM(RTRIM(@ActorCode)), N'');
    SET @IdempotencyKey = NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'');
    IF @SiteCode = N'' OR @LineList IS NULL OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 61410, 'Site, line list, actor and idempotency key are required.', 1;

    DECLARE @Xml xml = CONVERT(xml, N'<r><i>' + REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@LineList,
        N'&', N'&amp;'), N'<', N'&lt;'), N'>', N'&gt;'), N'"', N'&quot;'), N';', N'</i><i>') + N'</i></r>');
    DECLARE @Token TABLE(Pos int NOT NULL PRIMARY KEY, Token nvarchar(400) NOT NULL);
    INSERT @Token(Pos, Token)
    SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1', 'int'), LTRIM(RTRIM(T.C.value('.', 'nvarchar(400)')))
    FROM @Xml.nodes('/r/i') T(C);
    DELETE @Token WHERE Token = N'';

    DECLARE @Line TABLE(Seq int NOT NULL PRIMARY KEY, QrPayload nvarchar(400) NOT NULL, Qty decimal(19,6) NULL);
    INSERT @Line(Seq, QrPayload, Qty)
    SELECT ROW_NUMBER() OVER (ORDER BY Pos),
           LTRIM(RTRIM(LEFT(Token, LEN(Token) - CHARINDEX(N'=', REVERSE(Token))))),
           TRY_CONVERT(decimal(19,6), LTRIM(RTRIM(RIGHT(Token, CHARINDEX(N'=', REVERSE(Token)) - 1))))
    FROM @Token
    WHERE CHARINDEX(N'=', Token) > 1 AND CHARINDEX(N'=', REVERSE(Token)) > 1;

    IF (SELECT COUNT(*) FROM @Line) <> (SELECT COUNT(*) FROM @Token)
        THROW 61411, 'Danh sách dòng ghép sai định dạng (QR_thùng=SL;QR_thùng=SL).', 1;
    IF (SELECT COUNT(*) FROM @Line) NOT BETWEEN 2 AND 10
        THROW 61412, 'Tem ghép LOT linh kiện phải có từ 2 đến 10 thùng.', 1;
    IF EXISTS (SELECT 1 FROM @Line WHERE Qty IS NULL OR Qty <= 0 OR QrPayload = N'' OR LEN(QrPayload) > 120)
        THROW 61413, 'Mỗi dòng ghép phải có QR thùng hợp lệ và số lượng lớn hơn 0.', 1;
    IF EXISTS (SELECT QrPayload FROM @Line GROUP BY QrPayload HAVING COUNT(*) > 1)
        THROW 61414, 'Một thùng chỉ được đọc một lần trong một tem ghép.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @ExistingId bigint, @ExistingQr nvarchar(40);
        SELECT @ExistingId = ComponentLotCombineId, @ExistingQr = QrPayload
        FROM MES.FVN_ComponentLotCombine WITH (UPDLOCK, HOLDLOCK)
        WHERE IdempotencyKey = @IdempotencyKey;
        IF @ExistingId IS NOT NULL
        BEGIN
            IF (SELECT COUNT(*) FROM MES.FVN_ComponentLotCombineLine WHERE ComponentLotCombineId = @ExistingId) <> (SELECT COUNT(*) FROM @Line)
               OR EXISTS (SELECT 1 FROM @Line x WHERE NOT EXISTS
                    (SELECT 1 FROM MES.FVN_ComponentLotCombineLine y
                     WHERE y.ComponentLotCombineId = @ExistingId AND y.LineSeq = x.Seq
                       AND y.HandlingUnitQrPayload = x.QrPayload AND y.Quantity = x.Qty))
                THROW 61415, 'Khóa idempotency của tem ghép đã dùng cho danh sách thùng / số lượng khác.', 1;
            COMMIT TRANSACTION;
            EXEC MES.usp_FVN_ComponentLotCombine_Get @SiteCode, @ExistingQr;
            RETURN;
        END;

        -- Khóa theo cùng tài nguyên với tách / ghép thùng (226) để không chạy song song trên cùng một thùng.
        DECLARE @Lock int, @LockQr nvarchar(400), @Resource nvarchar(255);
        DECLARE lock_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT QrPayload FROM @Line ORDER BY QrPayload;
        OPEN lock_cursor;
        FETCH NEXT FROM lock_cursor INTO @LockQr;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @Resource = N'FVN_HU_SPLITMERGE:' + @LockQr;
            EXEC @Lock = sys.sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
            IF @Lock < 0
            BEGIN
                CLOSE lock_cursor; DEALLOCATE lock_cursor;
                THROW 61416, 'Không khóa được một thùng của tem ghép, thử lại sau.', 1;
            END;
            FETCH NEXT FROM lock_cursor INTO @LockQr;
        END;
        CLOSE lock_cursor; DEALLOCATE lock_cursor;

        IF EXISTS
        (
            SELECT 1 FROM @Line l
            JOIN MES.FVN_HandlingUnit h ON h.SiteCode = @SiteCode AND h.QrPayload = l.QrPayload
            WHERE (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId = h.HandlingUnitId) <> 1
        )
            THROW 61417, 'Chỉ ghép được thùng chứa đúng một mã linh kiện / một LOT.', 1;

        CREATE TABLE #Src
        (
            Seq int NOT NULL PRIMARY KEY,
            HandlingUnitId bigint NOT NULL,
            QrPayload nvarchar(120) NOT NULL,
            HandlingUnitStatus varchar(16) NOT NULL,
            ShippedAtUtc datetime2(3) NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            LotNo nvarchar(120) NOT NULL,
            Qty decimal(19,6) NOT NULL,
            PartNotIssuedQty decimal(19,6) NOT NULL
        );
        INSERT #Src(Seq, HandlingUnitId, QrPayload, HandlingUnitStatus, ShippedAtUtc, PartNo, MaterialLotId, LotNo, Qty, PartNotIssuedQty)
        SELECT l.Seq, h.HandlingUnitId, h.QrPayload, h.HandlingUnitStatus, h.ShippedAtUtc, c.PartNo, c.MaterialLotId, ml.LotNo, l.Qty,
               ISNULL(b.PartNotIssuedQty, 0)
        FROM @Line l
        JOIN MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK) ON h.SiteCode = @SiteCode AND h.QrPayload = l.QrPayload
        JOIN MES.FVN_HandlingUnitContent c WITH (UPDLOCK, HOLDLOCK) ON c.HandlingUnitId = h.HandlingUnitId
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = c.MaterialLotId
        LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId = h.HandlingUnitId AND b.MaterialLotId = c.MaterialLotId;

        IF (SELECT COUNT(*) FROM #Src) <> (SELECT COUNT(*) FROM @Line)
            THROW 61418, 'Có QR thùng không tồn tại trong Site này.', 1;
        IF EXISTS (SELECT 1 FROM #Src WHERE HandlingUnitStatus <> 'SEALED' OR ShippedAtUtc IS NOT NULL)
            THROW 61419, 'Chỉ ghép được thùng SEALED chưa giao (thùng đã VOID sau tách / ghép không dùng được).', 1;
        IF (SELECT COUNT(DISTINCT PartNo) FROM #Src) <> 1
            THROW 61420, 'Tất cả thùng của tem ghép phải cùng mã linh kiện.', 1;
        IF (SELECT COUNT(DISTINCT MaterialLotId) FROM #Src) <> (SELECT COUNT(*) FROM #Src)
            THROW 61421, 'Mỗi LOT chỉ ghép một lần trong tem ghép. Thùng cùng LOT hãy dùng GHÉP THÙNG CÙNG LOT.', 1;

        -- Giữ chỗ: phần đã nằm trong tem ghép OPEN khác.
        IF EXISTS
        (
            SELECT 1 FROM #Src s
            OUTER APPLY
            (
                SELECT SUM(y.Quantity) AS ReservedQty
                FROM MES.FVN_ComponentLotCombineLine y
                JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId = y.ComponentLotCombineId AND g.Status = 'OPEN'
                WHERE y.HandlingUnitId = s.HandlingUnitId
            ) r
            WHERE s.Qty > s.PartNotIssuedQty - ISNULL(r.ReservedQty, 0)
        )
            THROW 61422, 'Số lượng lấy vượt số còn tại PART của thùng (đã trừ phần giữ bởi tem ghép OPEN khác).', 1;

        -- Tồn canonical của LOT tại PART.
        IF EXISTS
        (
            SELECT 1 FROM #Src s
            OUTER APPLY
            (
                SELECT SUM(ib.OnHandQty - ib.ReservedQty) AS LotAvailableQty
                FROM MES.FVN_InventoryBalance ib
                JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = ib.SiteCode AND la.LocationNo = ib.LocationNo
                   AND la.AreaCount = 1 AND la.AreaCode = 'PART'
                WHERE ib.SiteCode = @SiteCode AND ib.PartNo = s.PartNo AND ib.MaterialLotId = s.MaterialLotId
                  AND ib.StockState = 'AVAILABLE' AND ib.OnHandQty > ib.ReservedQty
            ) a
            WHERE s.Qty > ISNULL(a.LotAvailableQty, 0)
        )
            THROW 61423, 'Số lượng lấy vượt tồn khả dụng của LOT tại 20-PART.', 1;

        DECLARE @PartNo nvarchar(100), @TotalQty decimal(19,6), @LotCount int, @Chain nvarchar(max), @Id bigint, @Qr nvarchar(40);
        SELECT TOP (1) @PartNo = PartNo FROM #Src;
        SELECT @TotalQty = SUM(Qty), @LotCount = COUNT(*) FROM #Src;
        SET @Chain = STUFF((
            SELECT N',' + LotNo + N'-' + FORMAT(Qty, N'0.######', 'en-US')
            FROM #Src ORDER BY Seq
            FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 1, N'');
        IF LEN(@Chain) > 1000 THROW 61424, 'Chuỗi LOT ghép quá dài (tối đa 1000 ký tự); giảm số thùng.', 1;

        INSERT MES.FVN_ComponentLotCombine(SiteCode, PartNo, TotalQty, LotCount, LotChain, IdempotencyKey, CreatedBy)
        VALUES(@SiteCode, @PartNo, @TotalQty, @LotCount, @Chain, @IdempotencyKey, @ActorCode);
        SET @Id = SCOPE_IDENTITY();

        INSERT MES.FVN_ComponentLotCombineLine(ComponentLotCombineId, LineSeq, HandlingUnitId, HandlingUnitQrPayload, MaterialLotId, LotNo, Quantity)
        SELECT @Id, Seq, HandlingUnitId, QrPayload, MaterialLotId, LotNo, Qty FROM #Src;

        SELECT @Qr = QrPayload FROM MES.FVN_ComponentLotCombine WHERE ComponentLotCombineId = @Id;
        COMMIT TRANSACTION;
        EXEC MES.usp_FVN_ComponentLotCombine_Get @SiteCode, @Qr;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local', 'lock_cursor') >= 0 CLOSE lock_cursor;
        IF CURSOR_STATUS('local', 'lock_cursor') > -3 DEALLOCATE lock_cursor;
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Void', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Void;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLotCombine_Void
    @SiteCode nvarchar(30), @CombineQrPayload nvarchar(40), @Reason nvarchar(400), @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @CombineQrPayload = LTRIM(RTRIM(ISNULL(@CombineQrPayload, N'')));
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    SET @ActorCode = NULLIF(LTRIM(RTRIM(@ActorCode)), N'');
    IF @SiteCode = N'' OR @CombineQrPayload = N'' OR @Reason IS NULL OR @ActorCode IS NULL
        THROW 61430, 'Site, combine QR, reason and actor are required.', 1;

    DECLARE @Status varchar(8);
    SELECT @Status = Status FROM MES.FVN_ComponentLotCombine WITH (UPDLOCK, HOLDLOCK)
    WHERE SiteCode = @SiteCode AND QrPayload = @CombineQrPayload;
    IF @Status IS NULL THROW 61405, 'Tem ghép LOT linh kiện không tồn tại trong Site này.', 1;
    IF @Status = 'ISSUED' THROW 61431, 'Tem ghép đã xuất, không hủy được.', 1;
    IF @Status = 'OPEN'
        UPDATE MES.FVN_ComponentLotCombine
           SET Status = 'VOID', VoidReason = @Reason, ClosedBy = @ActorCode, ClosedAtUtc = SYSUTCDATETIME()
         WHERE SiteCode = @SiteCode AND QrPayload = @CombineQrPayload AND Status = 'OPEN';
    EXEC MES.usp_FVN_ComponentLotCombine_Get @SiteCode, @CombineQrPayload;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_MarkIssued', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_MarkIssued;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLotCombine_MarkIssued
    @SiteCode nvarchar(30), @CombineQrPayload nvarchar(40), @IssueNo nvarchar(80), @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @CombineQrPayload = LTRIM(RTRIM(ISNULL(@CombineQrPayload, N'')));
    SET @IssueNo = NULLIF(LTRIM(RTRIM(@IssueNo)), N'');
    SET @ActorCode = NULLIF(LTRIM(RTRIM(@ActorCode)), N'');
    IF @SiteCode = N'' OR @CombineQrPayload = N'' OR @IssueNo IS NULL OR @ActorCode IS NULL
        THROW 61440, 'Site, combine QR, issue number and actor are required.', 1;

    DECLARE @Status varchar(8), @Prev nvarchar(80);
    SELECT @Status = Status, @Prev = IssueNo FROM MES.FVN_ComponentLotCombine WITH (UPDLOCK, HOLDLOCK)
    WHERE SiteCode = @SiteCode AND QrPayload = @CombineQrPayload;
    IF @Status IS NULL THROW 61405, 'Tem ghép LOT linh kiện không tồn tại trong Site này.', 1;
    IF @Status = 'VOID' THROW 61441, 'Tem ghép đã bị hủy.', 1;
    IF @Status = 'ISSUED' AND @Prev <> @IssueNo THROW 61442, 'Tem ghép đã được xuất cho phiếu khác.', 1;
    IF @Status = 'OPEN'
        UPDATE MES.FVN_ComponentLotCombine
           SET Status = 'ISSUED', IssueNo = @IssueNo, ClosedBy = @ActorCode, ClosedAtUtc = SYSUTCDATETIME()
         WHERE SiteCode = @SiteCode AND QrPayload = @CombineQrPayload AND Status = 'OPEN';
END;
GO

/* ==================== 2. Tách tem 2/3... phần ==================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_SplitMulti;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_SplitMulti
    @SiteCode nvarchar(30), @SourceQrPayload nvarchar(120), @QuantityList nvarchar(400),
    @Reason nvarchar(400), @ActorCode nvarchar(128), @IdempotencyKey nvarchar(170)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @SourceQrPayload = NULLIF(LTRIM(RTRIM(@SourceQrPayload)), N'');
    SET @QuantityList = NULLIF(LTRIM(RTRIM(@QuantityList)), N'');
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    SET @ActorCode = NULLIF(LTRIM(RTRIM(@ActorCode)), N'');
    SET @IdempotencyKey = NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'');
    IF @SiteCode = N'' OR @SourceQrPayload IS NULL OR @QuantityList IS NULL OR @Reason IS NULL
       OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 61450, 'Site, source QR, quantity list, reason, actor and idempotency key are required.', 1;

    DECLARE @Xml xml = CONVERT(xml, N'<r><i>' + REPLACE(@QuantityList, N';', N'</i><i>') + N'</i></r>');
    DECLARE @Part TABLE(Seq int NOT NULL PRIMARY KEY, Qty decimal(19,6) NULL, Raw nvarchar(60) NOT NULL);
    INSERT @Part(Seq, Raw, Qty)
    SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1', 'int'),
           LTRIM(RTRIM(T.C.value('.', 'nvarchar(60)'))),
           TRY_CONVERT(decimal(19,6), LTRIM(RTRIM(T.C.value('.', 'nvarchar(60)'))))
    FROM @Xml.nodes('/r/i') T(C);
    DECLARE @Parts int = (SELECT COUNT(*) FROM @Part);
    IF @Parts NOT BETWEEN 2 AND 10 THROW 61451, 'Tách tem phải chia thành 2 đến 10 phần.', 1;
    IF EXISTS (SELECT 1 FROM @Part WHERE Qty IS NULL OR Qty <= 0)
        THROW 61452, 'Mỗi phần tách phải có số lượng lớn hơn 0.', 1;

    DECLARE @Out TABLE(Seq int NOT NULL PRIMARY KEY, LineRole varchar(8) NOT NULL, HandlingUnitId bigint NOT NULL, SplitMergeId bigint NULL);

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Replay: cùng khóa đã chạy xong -> trả lại kết quả cũ.
        IF EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WITH (UPDLOCK, HOLDLOCK)
                   WHERE IdempotencyKey = @IdempotencyKey + N':2')
        BEGIN
            INSERT @Out(Seq, LineRole, HandlingUnitId, SplitMergeId)
            SELECT p.Seq, 'TARGET', t.HandlingUnitId, m.SplitMergeId
            FROM @Part p
            JOIN MES.FVN_HandlingUnitSplitMerge m ON m.IdempotencyKey = @IdempotencyKey + N':' + CONVERT(nvarchar(10), p.Seq)
                 AND m.OperationType = 'SPLIT' AND m.Status = 'POSTED'
            JOIN MES.FVN_HandlingUnitSplitMergeLine s ON s.SplitMergeId = m.SplitMergeId AND s.LineRole = 'SOURCE' AND s.Quantity = p.Qty
            JOIN MES.FVN_HandlingUnit sh ON sh.HandlingUnitId = s.HandlingUnitId AND sh.QrPayload = @SourceQrPayload
            JOIN MES.FVN_HandlingUnitSplitMergeLine t ON t.SplitMergeId = m.SplitMergeId AND t.LineRole = 'TARGET'
            WHERE p.Seq >= 2;
            IF (SELECT COUNT(*) FROM @Out) <> @Parts - 1
               OR EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge
                          WHERE IdempotencyKey = @IdempotencyKey + N':' + CONVERT(nvarchar(10), @Parts + 1))
                THROW 61453, 'Khóa idempotency tách tem đã dùng cho thùng / số lượng khác.', 1;
            INSERT @Out(Seq, LineRole, HandlingUnitId, SplitMergeId)
            SELECT 1, 'SOURCE', HandlingUnitId, NULL FROM MES.FVN_HandlingUnit WHERE SiteCode = @SiteCode AND QrPayload = @SourceQrPayload;
            COMMIT TRANSACTION;
            GOTO ReturnResult;
        END;
        IF EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE IdempotencyKey LIKE @IdempotencyKey + N':%')
            THROW 61453, 'Khóa idempotency tách tem đã dùng cho thùng / số lượng khác.', 1;

        DECLARE @Lock int, @Resource nvarchar(255) = N'FVN_HU_SPLITMERGE:' + @SourceQrPayload;
        EXEC @Lock = sys.sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @Lock < 0 THROW 61454, 'Không khóa được thùng cần tách, thử lại sau.', 1;

        DECLARE @HuId bigint, @PartNo nvarchar(100), @LotId bigint, @LotNo nvarchar(120), @ProductionLotCode nvarchar(120),
                @Status varchar(16), @ShippedAt datetime2(3), @EffectiveQty decimal(19,6), @PartQty decimal(19,6),
                @WipQty decimal(19,6), @IssuedQty decimal(19,6), @OpeningQty decimal(19,6), @ConsumedQty decimal(19,6),
                @NgQty decimal(19,6), @DirectReturnQty decimal(19,6), @ContentRows int;
        SELECT @HuId = h.HandlingUnitId, @Status = h.HandlingUnitStatus, @ShippedAt = h.ShippedAtUtc
        FROM MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK)
        WHERE h.SiteCode = @SiteCode AND h.QrPayload = @SourceQrPayload;
        IF @HuId IS NULL THROW 61455, 'Không tìm thấy QR thùng cần tách trong Site này.', 1;
        SELECT @ContentRows = COUNT(*) FROM MES.FVN_HandlingUnitContent WITH (UPDLOCK, HOLDLOCK) WHERE HandlingUnitId = @HuId;
        IF @ContentRows <> 1 THROW 61456, 'Chỉ tách được thùng chứa đúng một mã linh kiện / một LOT.', 1;
        SELECT @PartNo = c.PartNo, @LotId = c.MaterialLotId, @ProductionLotCode = c.ProductionLotCode
        FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId = @HuId;
        SELECT @LotNo = LotNo FROM MES.FVN_MaterialLot WHERE MaterialLotId = @LotId AND SiteCode = @SiteCode AND PartNo = @PartNo;
        SELECT @EffectiveQty = EffectivePackedQty, @PartQty = PartNotIssuedQty, @WipQty = WipRemainingQty,
               @IssuedQty = IssuedToWipQty, @OpeningQty = OpeningWipQty, @ConsumedQty = ConsumedQty,
               @NgQty = NgReturnedQty, @DirectReturnQty = DirectReturnedQty
        FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId = @HuId;
        IF @Status <> 'SEALED' OR @ShippedAt IS NOT NULL OR ISNULL(@LotNo, N'') = N''
           OR @EffectiveQty IS NULL OR @PartQty <> @EffectiveQty OR @WipQty <> 0
           OR @IssuedQty <> 0 OR @OpeningQty <> 0 OR @ConsumedQty <> 0 OR @NgQty <> 0 OR @DirectReturnQty <> 0
            THROW 61457, 'Chỉ tách được thùng SEALED còn nguyên tại PART (chưa xuất, chưa có WIP / tiêu hao / trả NG).', 1;
        IF (SELECT SUM(Qty) FROM @Part) <> @PartQty
            THROW 61458, 'Tổng số lượng các phần tách phải bằng đúng số lượng thùng gốc.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLotCombineLine y
                   JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId = y.ComponentLotCombineId AND g.Status = 'OPEN'
                   WHERE y.HandlingUnitId = @HuId)
            THROW 61459, 'Thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi tách.', 1;

        DECLARE @Prefix nvarchar(140) = N'FVN1|' + @LotNo + N'|';
        IF LEN(@Prefix) + 10 > 120 THROW 61460, 'LOT quá dài để tạo QR tem FVN1.', 1;
        -- Hai thùng khác nhau của cùng LOT tách đồng thời sẽ cùng tính MAX(TemNo)+1: khóa theo LOT khi cấp số tem.
        DECLARE @TemLock int, @TemResource nvarchar(255) = LEFT(N'FVN_COMPONENT_TEMNO:' + @SiteCode + N'|' + @LotNo, 255);
        EXEC @TemLock = sys.sp_getapplock @Resource = @TemResource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @TemLock < 0 THROW 61463, 'Không khóa được số tem của LOT, thử lại sau.', 1;

        INSERT @Out(Seq, LineRole, HandlingUnitId, SplitMergeId) VALUES(1, 'SOURCE', @HuId, NULL);

        DECLARE @Seq int = 2, @Qty decimal(19,6), @NextTemNo int, @ExistingTemNo int, @TargetQr nvarchar(120), @TargetCode nvarchar(80),
                @OperationId bigint, @SourceLineId bigint, @TargetHuId bigint, @TargetLineId bigint;
        WHILE @Seq <= @Parts
        BEGIN
            SELECT @Qty = Qty FROM @Part WHERE Seq = @Seq;

            SELECT @NextTemNo = ISNULL(MAX(TRY_CONVERT(int, RIGHT(h.QrPayload, CHARINDEX(N'|', REVERSE(h.QrPayload)) - 1))), 0) + 1
            FROM MES.FVN_HandlingUnit h
            WHERE LEFT(h.QrPayload, LEN(@Prefix)) = @Prefix;
            SET @NextTemNo = ISNULL(@NextTemNo, 1);
            SELECT @ExistingTemNo = ISNULL(MAX(TRY_CONVERT(int, TemNo)), 0)
            FROM MES.FVN_ComponentLot WHERE SiteCode = @SiteCode AND PartNo = @PartNo AND MaterialLotId = @LotId;
            IF @ExistingTemNo >= @NextTemNo SET @NextTemNo = @ExistingTemNo + 1;
            SET @TargetQr = @Prefix + CONVERT(nvarchar(10), @NextTemNo);
            WHILE EXISTS (SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload = @TargetQr)
               OR EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload = @TargetQr)
            BEGIN
                SET @NextTemNo += 1;
                SET @TargetQr = @Prefix + CONVERT(nvarchar(10), @NextTemNo);
            END;
            IF LEN(@TargetQr) > 120 THROW 61461, 'QR tem con vượt 120 ký tự.', 1;
            SET @TargetCode = N'TEM-' + REPLACE(CONVERT(nvarchar(36), NEWID()), N'-', N'');

            INSERT MES.FVN_HandlingUnitSplitMerge(SiteCode, OperationType, Reason, ActorCode, IdempotencyKey)
            VALUES(@SiteCode, 'SPLIT', @Reason, @ActorCode, @IdempotencyKey + N':' + CONVERT(nvarchar(10), @Seq));
            SET @OperationId = SCOPE_IDENTITY();
            INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId, LineSeq, LineRole, HandlingUnitId, SiteCode, PartNo, MaterialLotId, Quantity)
            VALUES(@OperationId, 1, 'SOURCE', @HuId, @SiteCode, @PartNo, @LotId, @Qty);
            SET @SourceLineId = SCOPE_IDENTITY();

            INSERT MES.FVN_HandlingUnit(SiteCode, ContainerCode, QrPayload, HandlingUnitType, HandlingUnitStatus, CreatedBy, SealedBy, SealedAtUtc)
            VALUES(@SiteCode, @TargetCode, @TargetQr, 'BOX', 'SEALED', @ActorCode, @ActorCode, SYSUTCDATETIME());
            SET @TargetHuId = SCOPE_IDENTITY();
            INSERT MES.FVN_HandlingUnitContent(HandlingUnitId, MaterialLotId, PartNo, InternalLotNo, ProductionLotCode, PackedQty, AddedBy)
            VALUES(@TargetHuId, @LotId, @PartNo, @LotNo, @ProductionLotCode, @Qty, @ActorCode);

            INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId, LineSeq, LineRole, HandlingUnitId, SiteCode, PartNo, MaterialLotId, Quantity)
            VALUES(@OperationId, 2, 'TARGET', @TargetHuId, @SiteCode, @PartNo, @LotId, @Qty);
            SET @TargetLineId = SCOPE_IDENTITY();

            INSERT MES.FVN_HandlingUnitMaterialEvent
                (HandlingUnitId, SiteCode, PartNo, MaterialLotId, EventType, Quantity, ReferenceNo, IdempotencyKey, ActorCode, SplitMergeLineId)
            VALUES
                (@HuId, @SiteCode, @PartNo, @LotId, 'SPLIT_OUT', @Qty, CONVERT(nvarchar(80), @OperationId),
                 N'SM:' + CONVERT(nvarchar(20), @OperationId) + N':' + CONVERT(nvarchar(20), @SourceLineId) + N':SPLIT_OUT', @ActorCode, @SourceLineId),
                (@TargetHuId, @SiteCode, @PartNo, @LotId, 'SPLIT_IN', @Qty, CONVERT(nvarchar(80), @OperationId),
                 N'SM:' + CONVERT(nvarchar(20), @OperationId) + N':' + CONVERT(nvarchar(20), @TargetLineId) + N':SPLIT_IN', @ActorCode, @TargetLineId);

            UPDATE MES.FVN_HandlingUnitSplitMerge SET Status = 'POSTED' WHERE SplitMergeId = @OperationId;
            INSERT @Out(Seq, LineRole, HandlingUnitId, SplitMergeId) VALUES(@Seq, 'TARGET', @TargetHuId, @OperationId);
            SET @Seq += 1;
        END;

        IF (SELECT PartNotIssuedQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId = @HuId)
           <> (SELECT Qty FROM @Part WHERE Seq = 1)
            THROW 61462, 'Sau khi tách, số lượng còn lại của thùng gốc không khớp phần 1.', 1;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

ReturnResult:
    SELECT o.Seq, o.LineRole, h.HandlingUnitId, h.ContainerCode, h.QrPayload, h.HandlingUnitStatus,
           p.Qty AS Quantity, o.SplitMergeId
    FROM @Out o
    JOIN @Part p ON p.Seq = o.Seq
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = o.HandlingUnitId
    ORDER BY o.Seq;
END;
GO

/* ==================== 3. Dữ liệu in tem thùng theo QR (tem con sau tách, in lại tem gốc) ==================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_LabelData;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_LabelData
    @SiteCode nvarchar(30), @QrList nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @QrList = NULLIF(LTRIM(RTRIM(@QrList)), N'');
    IF @SiteCode = N'' OR @QrList IS NULL THROW 61470, 'Site and QR list are required.', 1;

    DECLARE @Xml xml = CONVERT(xml, N'<r><i>' + REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@QrList,
        N'&', N'&amp;'), N'<', N'&lt;'), N'>', N'&gt;'), N'"', N'&quot;'), N';', N'</i><i>') + N'</i></r>');
    DECLARE @Qr TABLE(Pos int NOT NULL PRIMARY KEY, QrPayload nvarchar(400) NOT NULL);
    INSERT @Qr(Pos, QrPayload)
    SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1', 'int'), LTRIM(RTRIM(T.C.value('.', 'nvarchar(400)')))
    FROM @Xml.nodes('/r/i') T(C);
    DELETE @Qr WHERE QrPayload = N'';

    SELECT h.HandlingUnitId AS ComponentLotId,
           ISNULL(origin.LotIssueDate, CONVERT(date, h.CreatedAtUtc)) AS LotIssueDate,
           CONVERT(int, ROW_NUMBER() OVER (ORDER BY q.Pos)) AS Seq,
           b.PartNo, origin.PartDescription, origin.[LineNo], origin.SupplierCode, origin.SupplierName,
           h.QrPayload, b.LotNo,
           CASE WHEN h.QrPayload LIKE N'FVN1|%|%'
                THEN TRY_CONVERT(int, RIGHT(h.QrPayload, CHARINDEX(N'|', REVERSE(h.QrPayload)) - 1)) ELSE 0 END AS TemNo,
           CASE WHEN b.PartNotIssuedQty > 0 THEN b.PartNotIssuedQty ELSE b.EffectivePackedQty END AS IssuedQty,
           h.HandlingUnitStatus, b.PartNotIssuedQty, b.EffectivePackedQty, b.CartonMaterialState, h.ContainerCode
    FROM @Qr q
    JOIN MES.FVN_HandlingUnit h ON h.SiteCode = @SiteCode AND h.QrPayload = q.QrPayload
    JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId = h.HandlingUnitId
    OUTER APPLY
    (
        SELECT TOP (1) cl.LotIssueDate, pl.PartDescription, pl.[LineNo], po.SupplierCode, po.SupplierNameSnapshot AS SupplierName
        FROM MES.FVN_ComponentLot cl
        JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId = cl.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pl.PurchaseOrderId
        WHERE cl.SiteCode = h.SiteCode AND cl.PartNo = b.PartNo AND cl.MaterialLotId = b.MaterialLotId
        ORDER BY CASE WHEN cl.QrPayload = h.QrPayload THEN 0 ELSE 1 END, cl.ComponentLotId
    ) origin
    ORDER BY q.Pos;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLotCombine_Get        TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLotCombine_Create     TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLotCombine_Void       TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLotCombine_MarkIssued TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_SplitMulti         TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_LabelData          TO MES_Operator;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '233')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('233', N'Component: manual LOT combine label (FVNG) and multi-way tem split');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '233';
GO