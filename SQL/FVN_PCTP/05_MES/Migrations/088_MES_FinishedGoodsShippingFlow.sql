/*
 Migration 088: finished-goods (kho thành phẩm) shipping flow - labels + read-only procedures.
 Prerequisites: 021 (FIFO policy + slot inventory view), 034 (FG area), 087 (SHIPPING.FG_TOWER).

 1. dbo.FVN_sys_WorkflowStatusLabels
      FVN_sys_WorkflowTransitions only stores numeric transitions (ProcessCode, FromStatus, ToStatus), it has no
      per-status Vietnamese label. This companion table standardises the label of every status code used by the
      shipping screens: HANG_CHO_GIAO (FVN_HangChoGiao.TrangThai), PHIEU_TRA_HANG (FVN_PhieuTraHang.Status) and
      QT_CHUNG (FVN_PhieuXuLyBatThuong.Status). Seeds only; no existing row or application behaviour changes.
 2. dbo.FVN_sys_WorkflowTransitions: seeds the HANG_CHO_GIAO process exactly as the application already moves it
      (ChoGiao -> DangGiao/DaGiao, -> Huy) and the derived PHIEU_GIAO process (Chưa giao -> Đã xuất kho -> OK/NG).
      Also dbo.FVN_sys_WorkflowKeyDefinition + dbo.FVN_fn_DeliveryKey (one definition of the delivery key) and
      FVN_HangChoGiao.DeliveryKey (nullable). Nothing in the application reads the transition rows yet.
 3. MES.usp_FVN_FgFlow_Grid / MES.usp_FVN_FgFlow_Summary
      Read-only. One result row per EVENT of a stage (FlowStage ORDER / FIFO / QUEUE / ISSUED / RETURN / STOCK), so a
      single delivery order appears under ORDER and, when it has been picked, under FIFO and QUEUE too.

 Business rules (confirmed by the business owner):
   * FG warehouse = slots whose dbo.FVN_InventoryAreaSlot.AreaCode = 'FG'; stock = vFVN_PCTP_SlotInventory, StockState AVAILABLE.
   * A delivery document (phiếu) succeeds only when ALL of its lines are OK; DocOkPercent = OK lines / lines.
     Document key (confirmed) = Site | NGAYGIAO (yyyymmdd) | GIOGIAO | PO_NO | PO_ITEM, built ONLY by dbo.FVN_fn_DeliveryKey.
     Line result: a row saved in FVN_LUUPHIEUGIAOHANG = 'đã xuất kho' (ISSUED); its STATUSDOC OK / NG then gives OK / NG,
     IFS STATUSDOC = NG gives NG; a line with no saved row is PENDING (only PENDING lines can be late).
   * Late = still PENDING and NGAYGIAO + GIOGIAO < now. The business day starts at @DayStartHour (default 06:00): a
     GIOGIAO earlier than that hour belongs to the night shift, i.e. it is due on the NEXT calendar day. A GIOGIAO that
     cannot be parsed (e.g. '15,16') is due at the end of the business day.
   * FIFO violation = the Site/PartNo has EnforceFifo = 1 and the picked LOT is not the oldest LOT still available in
     the FG warehouse (oldest = ManufacturedDate, ties by MaterialLotId; confirmed, rule unchanged).
   * Queue (hàng chờ giao) = FVN_HangChoGiao with TrangThai ChoGiao / DangGiao. ChoGiao->Chờ giao, DangGiao->Đang giao,
     DaGiao->Đã giao, Huy->Hủy. 'Đã xuất kho' is NOT a queue status: it is the order-line state ISSUED (saved in LUUPHIEUGIAOHANG).
   * Queue key: FVN_HangChoGiao.DeliveryKey (new, nullable) holds the same key as the order lines. A queue row without
     DeliveryKey is still shown, flagged 'Chưa gắn khóa phiếu', and is not linked to any document.
   * The key definition (ordered columns) is stored in dbo.FVN_sys_WorkflowKeyDefinition next to the statuses/transitions of
     PHIEU_GIAO and HANG_CHO_GIAO, so every screen reads one definition.
 Default range: @FromDate NULL = current business day, @ToDate NULL = @FromDate.
 Nothing is written. Written without CREATE OR ALTER (same convention as 049 / 080 / 081 / 082).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55300, 'Migration 088 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 55301, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '034')
    THROW 55302, 'Migration 034 (FG area) must be applied before 088.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '087')
    THROW 55303, 'Migration 087 (SHIPPING.FG_TOWER) must be applied before 088.', 1;
IF OBJECT_ID(N'dbo.FVN_sys_WorkflowTransitions', N'U') IS NULL THROW 55304, 'dbo.FVN_sys_WorkflowTransitions is missing (migration 018).', 1;
GO

/* ---------------------------------------------------------------- 1. status labels */
IF OBJECT_ID(N'dbo.FVN_sys_WorkflowStatusLabels', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_sys_WorkflowStatusLabels
    (
        ProcessCode nvarchar(50)  NOT NULL,
        StatusValue int           NOT NULL,
        LabelVi     nvarchar(100) NOT NULL,
        IsTerminal  bit           NOT NULL CONSTRAINT DF_FVN_sys_WorkflowStatusLabels_Terminal DEFAULT (0),
        SortOrder   int           NOT NULL CONSTRAINT DF_FVN_sys_WorkflowStatusLabels_Sort DEFAULT (0),
        IsActive    bit           NOT NULL CONSTRAINT DF_FVN_sys_WorkflowStatusLabels_Active DEFAULT (1),
        CONSTRAINT PK_FVN_sys_WorkflowStatusLabels PRIMARY KEY (ProcessCode, StatusValue)
    );
END;
GO

INSERT dbo.FVN_sys_WorkflowStatusLabels (ProcessCode, StatusValue, LabelVi, IsTerminal, SortOrder)
SELECT v.ProcessCode, v.StatusValue, v.LabelVi, v.IsTerminal, v.SortOrder
FROM
(
    VALUES
    -- FVN_HangChoGiao.TrangThai (enum HangChoGiaoStatus: ChoGiao=1, DangGiao=2, DaGiao=3, Huy=90)
    (N'HANG_CHO_GIAO',  1, N'Chờ giao',                          0, 10),
    (N'HANG_CHO_GIAO',  2, N'Đang giao',                         0, 20),
    (N'HANG_CHO_GIAO',  3, N'Đã giao',                           1, 30),
    (N'HANG_CHO_GIAO', 90, N'Hủy',                               1, 90),
    -- FVN_PhieuTraHang.Status (enum PhieuTraHangStatus)
    (N'PHIEU_TRA_HANG',   0, N'Mới',                             0, 10),
    (N'PHIEU_TRA_HANG',  10, N'Chờ tạo phiếu bất thường',        0, 20),
    (N'PHIEU_TRA_HANG',  20, N'Đã tạo phiếu bất thường',         0, 30),
    (N'PHIEU_TRA_HANG',  30, N'Đang xử lý (QT chung)',           0, 40),
    (N'PHIEU_TRA_HANG',  75, N'Chờ giao lại bộ phận',            0, 75),
    (N'PHIEU_TRA_HANG',  80, N'Đã giao lại bộ phận',             0, 80),
    (N'PHIEU_TRA_HANG', 100, N'Hoàn tất',                        1, 100),
    (N'PHIEU_TRA_HANG', 900, N'Lỗi',                             1, 900),
    -- FVN_PhieuXuLyBatThuong.Status (enum QTChungStatus)
    (N'QT_CHUNG',   0, N'Mới',                                   0, 10),
    (N'QT_CHUNG',  10, N'Đã tạo phiếu bất thường',               0, 20),
    (N'QT_CHUNG',  20, N'Đã định hướng xử lý',                   0, 30),
    (N'QT_CHUNG',  25, N'Từ chối giao bù',                       0, 35),
    (N'QT_CHUNG',  30, N'Chờ giao bù',                           0, 40),
    (N'QT_CHUNG',  35, N'Đã giao bù',                            0, 45),
    (N'QT_CHUNG',  40, N'Đã xuất kho rework',                    0, 50),
    (N'QT_CHUNG',  50, N'Đã giao sản xuất',                      0, 60),
    (N'QT_CHUNG',  60, N'QC xác nhận sau rework',                0, 70),
    (N'QT_CHUNG',  70, N'Đã nhập lại kho (NG)',                  0, 80),
    (N'QT_CHUNG', 100, N'Hoàn tất',                              1, 100),
    (N'QT_CHUNG', 900, N'Hủy',                                   1, 900)
) v(ProcessCode, StatusValue, LabelVi, IsTerminal, SortOrder)
WHERE NOT EXISTS
(
    SELECT 1 FROM dbo.FVN_sys_WorkflowStatusLabels l
    WHERE l.ProcessCode = v.ProcessCode AND l.StatusValue = v.StatusValue
);
GO

/* 1b. 'Đã xuất kho' is an order-line state (saved in FVN_LUUPHIEUGIAOHANG), not a queue status: relabel queue DangGiao. */
UPDATE dbo.FVN_sys_WorkflowStatusLabels
SET LabelVi = N'Đang giao'
WHERE ProcessCode = N'HANG_CHO_GIAO' AND StatusValue = 2 AND LabelVi = N'Đã xuất kho / đang giao';
GO

/* 1c. PHIEU_GIAO = state of one delivery order line (Site|NGAYGIAO|GIOGIAO|PO_NO|PO_ITEM). Derived by the read-only grid,
       stored here so labels and allowed transitions live in the same workflow tables as the other processes. */
INSERT dbo.FVN_sys_WorkflowStatusLabels (ProcessCode, StatusValue, LabelVi, IsTerminal, SortOrder)
SELECT v.ProcessCode, v.StatusValue, v.LabelVi, v.IsTerminal, v.SortOrder
FROM
(
    VALUES
    (N'PHIEU_GIAO', 1, N'Chưa giao',   0, 10),
    (N'PHIEU_GIAO', 2, N'Đã xuất kho', 0, 20),
    (N'PHIEU_GIAO', 3, N'Giao OK',     1, 30),
    (N'PHIEU_GIAO', 4, N'Giao NG',     1, 40)
) v(ProcessCode, StatusValue, LabelVi, IsTerminal, SortOrder)
WHERE NOT EXISTS
(
    SELECT 1 FROM dbo.FVN_sys_WorkflowStatusLabels l
    WHERE l.ProcessCode = v.ProcessCode AND l.StatusValue = v.StatusValue
);
GO

/* 1d. One definition of the delivery key (ordered source columns), shared by orders / saved deliveries / queue. */
IF OBJECT_ID(N'dbo.FVN_sys_WorkflowKeyDefinition', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_sys_WorkflowKeyDefinition
    (
        ProcessCode  nvarchar(50)  NOT NULL,
        KeyOrder     tinyint       NOT NULL,
        SourceColumn nvarchar(50)  NOT NULL,
        Note         nvarchar(200) NULL,
        IsActive     bit           NOT NULL CONSTRAINT DF_FVN_sys_WorkflowKeyDefinition_Active DEFAULT (1),
        CONSTRAINT PK_FVN_sys_WorkflowKeyDefinition PRIMARY KEY (ProcessCode, KeyOrder)
    );
END;
GO

INSERT dbo.FVN_sys_WorkflowKeyDefinition (ProcessCode, KeyOrder, SourceColumn, Note)
SELECT p.ProcessCode, k.KeyOrder, k.SourceColumn, k.Note
FROM (VALUES (N'PHIEU_GIAO'), (N'HANG_CHO_GIAO')) p(ProcessCode)
CROSS JOIN
(
    VALUES (1, N'SiteCode', N'Site'),
           (2, N'NGAYGIAO',  N'Ngày giao, định dạng yyyymmdd'),
           (3, N'GIOGIAO',   N'Giờ giao, giữ nguyên chuỗi đã cắt khoảng trắng'),
           (4, N'PO_NO',     NULL),
           (5, N'PO_ITEM',   NULL)
) k(KeyOrder, SourceColumn, Note)
WHERE NOT EXISTS
(
    SELECT 1 FROM dbo.FVN_sys_WorkflowKeyDefinition d
    WHERE d.ProcessCode = p.ProcessCode AND d.KeyOrder = k.KeyOrder
);
GO

IF OBJECT_ID(N'dbo.FVN_fn_DeliveryKey', N'FN') IS NOT NULL DROP FUNCTION dbo.FVN_fn_DeliveryKey;
GO
CREATE FUNCTION dbo.FVN_fn_DeliveryKey
(
    @SiteCode nvarchar(30), @NgayGiao date, @GioGiao nvarchar(500), @PoNo nvarchar(500), @PoItem nvarchar(500)
)
RETURNS nvarchar(1000)
WITH SCHEMABINDING
AS
BEGIN
    /* Order of parts must match dbo.FVN_sys_WorkflowKeyDefinition (PHIEU_GIAO / HANG_CHO_GIAO). */
    RETURN ISNULL(LTRIM(RTRIM(@SiteCode)), N'') + N'|' + ISNULL(CONVERT(nvarchar(8), @NgayGiao, 112), N'') + N'|'
         + ISNULL(LTRIM(RTRIM(@GioGiao)), N'') + N'|' + ISNULL(LTRIM(RTRIM(@PoNo)), N'') + N'|' + ISNULL(LTRIM(RTRIM(@PoItem)), N'');
END;
GO

/* 1e. Queue rows carry the same key. Additive nullable column; the code that queues goods must fill it with
       dbo.FVN_fn_DeliveryKey (see PCTP.Modules.MesPlanning.DeliveryKey.Build). Nothing is backfilled by guesswork. */
IF COL_LENGTH(N'dbo.FVN_HangChoGiao', N'DeliveryKey') IS NULL
    ALTER TABLE dbo.FVN_HangChoGiao ADD DeliveryKey nvarchar(1000) NULL;
GO

/* ---------------------------------------------------------------- 2. HANG_CHO_GIAO transitions (as the app already does) */
INSERT dbo.FVN_sys_WorkflowTransitions (ProcessCode, FromStatus, ToStatus, ActionName, Description, IsActive)
SELECT v.ProcessCode, v.FromStatus, v.ToStatus, v.ActionName, v.Description, 1
FROM
(
    VALUES
    (N'HANG_CHO_GIAO', 1,  2, N'XUAT_KHO',  N'Xuất kho cho phiếu giao'),
    (N'HANG_CHO_GIAO', 2,  3, N'GIAO_XONG', N'Giao hàng thành công'),
    (N'HANG_CHO_GIAO', 1,  3, N'GIAO_XONG', N'Giao thẳng từ hàng chờ (StockExportService)'),
    (N'HANG_CHO_GIAO', 1, 90, N'HUY',       N'Hủy dòng hàng chờ giao'),
    (N'HANG_CHO_GIAO', 2, 90, N'HUY',       N'Hủy dòng đã xuất kho'),
    (N'PHIEU_GIAO',    1,  2, N'LUU_PHIEU', N'Lưu phiếu giao (FVN_LUUPHIEUGIAOHANG) = đã xuất kho'),
    (N'PHIEU_GIAO',    2,  3, N'GIAO_OK',   N'Phiếu giao STATUSDOC = OK'),
    (N'PHIEU_GIAO',    2,  4, N'GIAO_NG',   N'Phiếu giao STATUSDOC = NG'),
    (N'PHIEU_GIAO',    1,  4, N'GIAO_NG',   N'IFS STATUSDOC = NG khi chưa lưu phiếu')
) v(ProcessCode, FromStatus, ToStatus, ActionName, Description)
WHERE NOT EXISTS
(
    SELECT 1 FROM dbo.FVN_sys_WorkflowTransitions t
    WHERE t.ProcessCode = v.ProcessCode AND t.FromStatus = v.FromStatus
      AND t.ToStatus = v.ToStatus AND t.ActionName = v.ActionName
);
GO

/* ---------------------------------------------------------------- 3. grid */
IF OBJECT_ID(N'MES.usp_FVN_FgFlow_Grid', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_FgFlow_Grid;
GO
CREATE PROCEDURE MES.usp_FVN_FgFlow_Grid
    @SiteCode     nvarchar(30),
    @FromDate     date = NULL,
    @ToDate       date = NULL,
    @DayStartHour tinyint = 6
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55310, 'SiteCode is required.', 1;
    IF @DayStartHour > 23 THROW 55311, 'DayStartHour must be 0..23.', 1;

    DECLARE @Now datetime = GETDATE();
    DECLARE @BizToday date = CONVERT(date, DATEADD(HOUR, -@DayStartHour, @Now));
    SET @FromDate = ISNULL(@FromDate, @BizToday);
    SET @ToDate   = ISNULL(@ToDate, @FromDate);

    CREATE TABLE #Out
    (
        FlowStage nvarchar(12) NOT NULL, RowKey nvarchar(600) NULL, SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(500) NULL, DeliveryDate date NULL, DueAt datetime NULL,
        PartNo nvarchar(500) NULL, PartDescription nvarchar(500) NULL, LotNo nvarchar(500) NULL,
        Qty decimal(19,4) NULL, LocationText nvarchar(300) NULL,
        StatusCode nvarchar(30) NULL, StatusText nvarchar(100) NULL,
        IsLate bit NOT NULL DEFAULT (0), FifoState nvarchar(12) NULL,
        DocKey nvarchar(1000) NULL, DocLines int NULL, DocOkLines int NULL, DocOkPercent decimal(5,1) NULL,
        Warning nvarchar(2000) NULL,
        OnHandQty decimal(19,4) NULL, ReservedQty decimal(19,4) NULL, AvailableQty decimal(19,4) NULL,
        HangChoGiaoId int NULL, DeliveryRowId bigint NULL, ReturnSlipId int NULL
    );

    /* ---- FG stock per lot (FG area slots only) */
    SELECT v.SiteCode, v.PartNo, MAX(v.PartDescription) AS PartDescription, v.MaterialLotId, v.LotNo, v.ManufacturedDate,
           SUM(v.OnHandQty) AS OnHandQty, SUM(v.ReservedQty) AS ReservedQty, SUM(v.AvailableQty) AS AvailableQty,
           MIN(v.RackName + N' / ' + CONVERT(nvarchar(20), v.SlotNumber)) AS LocationText
    INTO #Fg
    FROM dbo.vFVN_PCTP_SlotInventory v
    JOIN dbo.FVN_InventoryAreaSlot ar
      ON ar.SiteCode = v.SiteCode AND ar.SlotId = v.SlotId AND ar.AreaCode = N'FG' AND ar.IsActive = 1
    WHERE v.SiteCode = @SiteCode AND v.StockState = N'AVAILABLE' AND v.SlotIsActive = 1
    GROUP BY v.SiteCode, v.PartNo, v.MaterialLotId, v.LotNo, v.ManufacturedDate;

    /* ---- IFS delivery order lines (MP + SP snapshots) in the date range */
    SELECT x.* INTO #Lines FROM
    (
        SELECT SiteCode, CONVERT(nvarchar(8), N'IFS') AS Src, SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG WHERE SiteCode = @SiteCode
        UNION ALL
        SELECT SiteCode, N'IFS_SP', SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG_SP WHERE SiteCode = @SiteCode
    ) x;

    SELECT l.*, d.NgayGiao, g.Hh, g.Mm
    INTO #L
    FROM #Lines l
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(date, l.NGAYGIAO, 103), TRY_CONVERT(date, l.NGAYGIAO)) AS NgayGiao) d
    CROSS APPLY (SELECT REPLACE(REPLACE(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(l.GIOGIAO, N''))), N'''', N''), N'H', N''), N'h', N''), N' ', N'') AS G) s
    CROSS APPLY (SELECT
            CASE WHEN s.G = N'' OR s.G LIKE N'%,%' OR s.G LIKE N'%+%' THEN NULL
                 ELSE TRY_CONVERT(int, CASE WHEN CHARINDEX(N':', s.G) > 0 THEN LEFT(s.G, CHARINDEX(N':', s.G) - 1) ELSE s.G END) END AS Hh,
            CASE WHEN CHARINDEX(N':', s.G) > 0 THEN TRY_CONVERT(int, SUBSTRING(s.G, CHARINDEX(N':', s.G) + 1, 2)) ELSE 0 END AS Mm) g
    WHERE d.NgayGiao BETWEEN @FromDate AND @ToDate;

    SELECT l.*,
           CASE WHEN l.Hh BETWEEN 0 AND 23 AND l.Mm BETWEEN 0 AND 59
                THEN DATEADD(DAY, CASE WHEN l.Hh < @DayStartHour THEN 1 ELSE 0 END,
                             DATEADD(MINUTE, l.Hh * 60 + l.Mm, CONVERT(datetime, l.NgayGiao)))
                ELSE DATEADD(HOUR, @DayStartHour, CONVERT(datetime, DATEADD(DAY, 1, l.NgayGiao))) END AS DueAt,
           CASE WHEN ISNULL(del.NgRows, 0) > 0 THEN N'NG'
                WHEN ISNULL(del.OkRows, 0) > 0 THEN N'OK'
                WHEN UPPER(LTRIM(RTRIM(ISNULL(l.STATUSDOC, N'')))) = N'NG' THEN N'NG'
                WHEN ISNULL(del.SavedRows, 0) > 0 THEN N'ISSUED'
                ELSE N'PENDING' END AS LineState,
           dbo.FVN_fn_DeliveryKey(l.SiteCode, l.NgayGiao, l.GIOGIAO, l.PO_NO, l.PO_ITEM) AS DocKey
    INTO #LD
    FROM #L l
    OUTER APPLY
    (
        SELECT COUNT(*) AS SavedRows,
               SUM(CASE WHEN UPPER(LTRIM(RTRIM(u.STATUSDOC))) = N'OK' THEN 1 ELSE 0 END) AS OkRows,
               SUM(CASE WHEN UPPER(LTRIM(RTRIM(u.STATUSDOC))) = N'NG' THEN 1 ELSE 0 END) AS NgRows
        FROM dbo.FVN_LUUPHIEUGIAOHANG u
        WHERE u.SiteCode = l.SiteCode AND u.MAHANG = l.MAHANG
          AND ISNULL(u.CUA, N'') = ISNULL(l.CUA, N'') AND ISNULL(u.TRUYEN, N'') = ISNULL(l.TRUYEN, N'')
          AND CONVERT(date, u.NGAYGIAO) = l.NgayGiao AND ISNULL(u.GIOGIAO, N'') = ISNULL(l.GIOGIAO, N'')
          AND ISNULL(CONVERT(nvarchar(20), u.STT), N'') = ISNULL(l.STT, N'')
          /* PO is part of the key; a saved row without PO (legacy save) still matches on the other columns. */
          AND (NULLIF(LTRIM(RTRIM(u.PO_NO)), N'') IS NULL
               OR (ISNULL(LTRIM(RTRIM(u.PO_NO)), N'') = ISNULL(LTRIM(RTRIM(l.PO_NO)), N'')
                   AND ISNULL(LTRIM(RTRIM(u.PO_ITEM)), N'') = ISNULL(LTRIM(RTRIM(l.PO_ITEM)), N'')))
    ) del;

    /* ---- 01 ORDER */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, DueAt, PartNo, PartDescription, LotNo, Qty,
                 StatusCode, StatusText, IsLate, DocKey, DocLines, DocOkLines, DocOkPercent, Warning)
    SELECT N'ORDER', ld.Src + N':' + CONVERT(nvarchar(20), ld.SnapshotRowId), ld.SiteCode,
           ISNULL(ld.CUSTOMER_NO, ld.CUA), ld.NgayGiao, ld.DueAt, ISNULL(ld.PartNo, ld.MAHANG), ld.TENHANG, ld.LOT,
           ld.SOLUONG, ld.LineState,
           CASE ld.LineState WHEN N'OK' THEN N'Giao OK' WHEN N'NG' THEN N'Giao NG' WHEN N'ISSUED' THEN N'Đã xuất kho' ELSE N'Chưa giao' END,
           CONVERT(bit, CASE WHEN ld.LineState = N'PENDING' AND ld.DueAt < @Now THEN 1 ELSE 0 END),
           ld.DocKey,
           COUNT(*) OVER (PARTITION BY ld.DocKey),
           SUM(CASE WHEN ld.LineState = N'OK' THEN 1 ELSE 0 END) OVER (PARTITION BY ld.DocKey),
           CONVERT(decimal(5,1), 100.0 * SUM(CASE WHEN ld.LineState = N'OK' THEN 1 ELSE 0 END) OVER (PARTITION BY ld.DocKey)
                                 / NULLIF(COUNT(*) OVER (PARTITION BY ld.DocKey), 0)),
           CASE WHEN ld.LineState = N'PENDING' AND ld.DueAt < @Now THEN N'Trễ giờ giao ' + CONVERT(nvarchar(16), ld.DueAt, 120)
                WHEN ld.LineState = N'NG' THEN N'Dòng giao NG' END
    FROM #LD ld;

    /* ---- 02 FIFO: one row per pick detail of the pending queue, only for Site/PartNo with EnforceFifo = 1 */
    SELECT h.Id AS HangChoGiaoId, h.DinhDanhPhieuGiao, h.DeliveryKey, h.PartNo, pd.LotNo, pd.Quantity,
           ml.MaterialLotId AS PickedLotId, ml.ManufacturedDate AS PickedDate,
           CONVERT(bit, CASE WHEN fc.EnforceFifo = 1 THEN 1 ELSE 0 END) AS Enforce
    INTO #Pick
    FROM dbo.FVN_HangChoGiao h
    JOIN dbo.FVN_HangChoGiaoPickDetail pd ON pd.SiteCode = h.SiteCode AND pd.HangChoGiaoId = h.Id
    LEFT JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode = pd.SiteCode AND ml.PartNo = pd.PartNo
     AND (ml.MaterialLotId = pd.MaterialLotId OR (pd.MaterialLotId IS NULL AND ml.LotNo = pd.LotNo))
    LEFT JOIN dbo.FVN_ItemFifoConfig fc ON fc.SiteCode = h.SiteCode AND fc.PartNo = pd.PartNo
    WHERE h.SiteCode = @SiteCode AND h.TrangThai IN (N'ChoGiao', N'DangGiao');

    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, StatusCode, StatusText, FifoState, Warning, HangChoGiaoId, DocKey)
    SELECT N'FIFO', ISNULL(p.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), p.HangChoGiaoId)), @SiteCode, p.PartNo,
           ip.Description, p.LotNo, p.Quantity,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'Đạt FIFO' ELSE N'Sai thứ tự LOT' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NOT NULL THEN N'Phải xuất LOT ' + o.OldestLotNo + N' trước LOT ' + p.LotNo END,
           p.HangChoGiaoId, p.DeliveryKey
    FROM #Pick p
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = p.PartNo
    OUTER APPLY
    (
        /* Oldest FG lot that is still available and older than the picked lot. A picked lot without a
           ManufacturedDate sorts last (9999-12-31); ties are broken by MaterialLotId. */
        SELECT TOP (1) f.LotNo AS OldestLotNo
        FROM #Fg f
        WHERE f.PartNo = p.PartNo
          AND f.AvailableQty > 0
          AND f.MaterialLotId <> ISNULL(p.PickedLotId, -1)
          AND (ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')) < ISNULL(p.PickedDate, CONVERT(date, '99991231'))
               OR (ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')) = ISNULL(p.PickedDate, CONVERT(date, '99991231'))
                   AND f.MaterialLotId < ISNULL(p.PickedLotId, 9223372036854775807)))
        ORDER BY ISNULL(f.ManufacturedDate, CONVERT(date, '99991231')), f.MaterialLotId
    ) o
    WHERE p.Enforce = 1;

    /* ---- 03 QUEUE: hàng chờ giao còn mở */
    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, LocationText, StatusCode, StatusText, Warning, HangChoGiaoId, DocKey)
    SELECT N'QUEUE', ISNULL(h.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), h.Id)), h.SiteCode, h.PartNo, ip.Description,
           ISNULL(h.LotThung, h.LotGoc), h.SoLuong, f.LocationText, h.TrangThai,
           ISNULL(lb.LabelVi, h.TrangThai) + N' · ' + h.LoaiYeuCauGiao,
           CASE WHEN NULLIF(h.DeliveryKey, N'') IS NULL THEN N'Chưa gắn khóa phiếu' END, h.Id, NULLIF(h.DeliveryKey, N'')
    FROM dbo.FVN_HangChoGiao h
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = h.PartNo
    LEFT JOIN #Fg f ON f.PartNo = h.PartNo AND f.MaterialLotId = h.MaterialLotId
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb
      ON lb.ProcessCode = N'HANG_CHO_GIAO'
     AND lb.StatusValue = CASE h.TrangThai WHEN N'ChoGiao' THEN 1 WHEN N'DangGiao' THEN 2 WHEN N'DaGiao' THEN 3 WHEN N'Huy' THEN 90 END
    WHERE h.SiteCode = @SiteCode AND h.TrangThai IN (N'ChoGiao', N'DangGiao');

    /* ---- 04 ISSUED: phiếu giao đã lưu trong khoảng ngày */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, PartNo, PartDescription, LotNo, Qty,
                 StatusCode, StatusText, DocKey, DeliveryRowId, Warning)
    SELECT N'ISSUED', N'LUU:' + CONVERT(nvarchar(20), u.DeliveryRowId), u.SiteCode,
           ISNULL(u.CustomerCode, u.CUA), CONVERT(date, u.NGAYGIAO), ISNULL(u.PartNo, u.MAHANG), u.TENHANG, u.LOT, u.SOLUONG,
           UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N'')))),
           CASE UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N''))))
                WHEN N'OK' THEN N'Giao OK' WHEN N'NG' THEN N'Giao NG' ELSE N'Đã xuất kho' END,
           dbo.FVN_fn_DeliveryKey(u.SiteCode, CONVERT(date, u.NGAYGIAO), u.GIOGIAO, u.PO_NO, u.PO_ITEM),
           u.DeliveryRowId,
           CASE WHEN UPPER(LTRIM(RTRIM(ISNULL(u.STATUSDOC, N'')))) = N'NG' THEN N'Dòng giao NG' END
    FROM dbo.FVN_LUUPHIEUGIAOHANG u
    WHERE u.SiteCode = @SiteCode AND CONVERT(date, u.NGAYGIAO) BETWEEN @FromDate AND @ToDate;

    /* ---- 05 RETURN: phiếu trả hàng còn mở + phiếu xử lý bất thường còn mở */
    INSERT #Out (FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, PartNo, LotNo, Qty, StatusCode, StatusText, ReturnSlipId)
    SELECT N'RETURN', N'TRA:' + t.SoPhieu, t.SiteCode, t.CustomerNo, CONVERT(date, t.NgayPhatHanh), ct.PartNo, ct.LotNo,
           ISNULL(ct.Qty, 0), CONVERT(nvarchar(30), t.Status), ISNULL(lb.LabelVi, CONVERT(nvarchar(30), t.Status)), t.Id
    FROM dbo.FVN_PhieuTraHang t
    OUTER APPLY (SELECT MIN(c.PartNo) AS PartNo, MIN(c.LotNo) AS LotNo, SUM(c.SoLuong) AS Qty
                 FROM dbo.FVN_PhieuTraHangCT c WHERE c.SiteCode = t.SiteCode AND c.PhieuTraHangId = t.Id) ct
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb ON lb.ProcessCode = N'PHIEU_TRA_HANG' AND lb.StatusValue = t.Status
    WHERE t.SiteCode = @SiteCode AND t.Status NOT IN (100, 900);

    INSERT #Out (FlowStage, RowKey, SiteCode, DeliveryDate, PartNo, LotNo, Qty, StatusCode, StatusText, Warning, ReturnSlipId)
    SELECT N'RETURN', N'XLBT:' + x.SoPhieu, x.SiteCode, CONVERT(date, x.CreatedAt), x.MaSanPham, x.SoLoLoi, x.SoLuongLoi,
           CONVERT(nvarchar(30), x.Status), ISNULL(lb.LabelVi, CONVERT(nvarchar(30), x.Status)), x.NoiDungBatThuong, x.Id
    FROM dbo.FVN_PhieuXuLyBatThuong x
    LEFT JOIN dbo.FVN_sys_WorkflowStatusLabels lb ON lb.ProcessCode = N'QT_CHUNG' AND lb.StatusValue = x.Status
    WHERE x.SiteCode = @SiteCode AND x.Status NOT IN (100, 900);

    /* ---- 06 STOCK: tồn thành phẩm theo LOT trong kho FG */
    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, LocationText, StatusCode, StatusText,
                 OnHandQty, ReservedQty, AvailableQty)
    SELECT N'STOCK', N'FG:' + f.PartNo + N'|' + ISNULL(f.LotNo, N''), f.SiteCode, f.PartNo, f.PartDescription, f.LotNo,
           f.AvailableQty, f.LocationText, N'FG',
           CASE WHEN f.AvailableQty > 0 THEN N'Còn khả dụng' ELSE N'Đã giữ chỗ hết' END,
           f.OnHandQty, f.ReservedQty, f.AvailableQty
    FROM #Fg f
    WHERE f.OnHandQty > 0;

    SELECT FlowStage, RowKey, SiteCode, CustomerNo, DeliveryDate, DueAt, PartNo, PartDescription, LotNo, Qty, LocationText,
           StatusCode, StatusText, IsLate, FifoState, DocKey, DocLines, DocOkLines, DocOkPercent, Warning,
           OnHandQty, ReservedQty, AvailableQty, HangChoGiaoId, DeliveryRowId, ReturnSlipId
    FROM #Out
    ORDER BY CASE FlowStage WHEN N'ORDER' THEN 1 WHEN N'FIFO' THEN 2 WHEN N'QUEUE' THEN 3 WHEN N'ISSUED' THEN 4
                            WHEN N'RETURN' THEN 5 ELSE 6 END,
             IsLate DESC, DueAt, RowKey;
END;
GO

/* ---------------------------------------------------------------- 4. summary (one row; reuses the grid) */
IF OBJECT_ID(N'MES.usp_FVN_FgFlow_Summary', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_FgFlow_Summary;
GO
CREATE PROCEDURE MES.usp_FVN_FgFlow_Summary
    @SiteCode     nvarchar(30),
    @FromDate     date = NULL,
    @ToDate       date = NULL,
    @DayStartHour tinyint = 6
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL THROW 55320, 'SiteCode is required.', 1;
    IF @DayStartHour > 23 THROW 55321, 'DayStartHour must be 0..23.', 1;

    DECLARE @Now datetime = GETDATE();
    DECLARE @BizToday date = CONVERT(date, DATEADD(HOUR, -@DayStartHour, @Now));
    SET @FromDate = ISNULL(@FromDate, @BizToday);
    SET @ToDate   = ISNULL(@ToDate, @FromDate);

    CREATE TABLE #G
    (
        FlowStage nvarchar(12), RowKey nvarchar(600), SiteCode nvarchar(30), CustomerNo nvarchar(500), DeliveryDate date,
        DueAt datetime, PartNo nvarchar(500), PartDescription nvarchar(500), LotNo nvarchar(500), Qty decimal(19,4),
        LocationText nvarchar(300), StatusCode nvarchar(30), StatusText nvarchar(100), IsLate bit, FifoState nvarchar(12),
        DocKey nvarchar(1000), DocLines int, DocOkLines int, DocOkPercent decimal(5,1), Warning nvarchar(2000),
        OnHandQty decimal(19,4), ReservedQty decimal(19,4), AvailableQty decimal(19,4),
        HangChoGiaoId int, DeliveryRowId bigint, ReturnSlipId int
    );
    INSERT #G EXEC MES.usp_FVN_FgFlow_Grid @SiteCode, @FromDate, @ToDate, @DayStartHour;

    /* Ledger window = business days [FromDate, ToDate]; "today" window = current business day. */
    DECLARE @RangeStart datetime = DATEADD(HOUR, @DayStartHour, CONVERT(datetime, @FromDate));
    DECLARE @RangeEnd   datetime = DATEADD(HOUR, @DayStartHour, CONVERT(datetime, DATEADD(DAY, 1, @ToDate)));
    DECLARE @TodayStart datetime = DATEADD(HOUR, @DayStartHour, CONVERT(datetime, @BizToday));
    DECLARE @TodayEnd   datetime = DATEADD(DAY, 1, @TodayStart);

    SELECT
        (SELECT COUNT(DISTINCT DocKey) FROM #G WHERE FlowStage = N'ORDER')                                      AS OrderDocCount,
        (SELECT COUNT(*) FROM #G WHERE FlowStage = N'ORDER')                                                    AS OrderLineCount,
        (SELECT COUNT(DISTINCT CASE WHEN IsLate = 1 THEN DocKey END) FROM #G WHERE FlowStage = N'ORDER')        AS OrderLateDocCount,
        (SELECT COUNT(DISTINCT CASE WHEN DocLines = DocOkLines THEN DocKey END) FROM #G WHERE FlowStage = N'ORDER') AS DocSuccessCount,
        (SELECT CONVERT(decimal(5,1), 100.0 * SUM(CASE WHEN StatusCode = N'OK' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0))
           FROM #G WHERE FlowStage = N'ORDER')                                                                  AS LineOkPercent,
        (SELECT COUNT(*) FROM #G WHERE FlowStage = N'FIFO' AND FifoState = N'OK')                               AS FifoOkCount,
        (SELECT COUNT(*) FROM #G WHERE FlowStage = N'FIFO' AND FifoState = N'VIOLATION')                        AS FifoViolationCount,
        (SELECT COUNT(DISTINCT ISNULL(DocKey, RowKey)) FROM #G WHERE FlowStage = N'QUEUE')                      AS QueueDocCount,
        (SELECT ISNULL(SUM(Qty), 0) FROM #G WHERE FlowStage = N'QUEUE')                                         AS QueueQty,
        (SELECT COUNT(*) FROM dbo.FVN_DeliveryCommandLedger
          WHERE SiteCode = @SiteCode AND OccurredAt >= @RangeStart AND OccurredAt < @RangeEnd)                  AS IssuedDocCount,
        (SELECT ISNULL(SUM(TotalQuantity), 0) FROM dbo.FVN_DeliveryCommandLedger
          WHERE SiteCode = @SiteCode AND OccurredAt >= @RangeStart AND OccurredAt < @RangeEnd)                  AS IssuedQty,
        (SELECT COUNT(*) FROM #G WHERE FlowStage = N'RETURN' AND RowKey LIKE N'TRA:%')                          AS ReturnOpenCount,
        (SELECT ISNULL(SUM(Qty), 0) FROM #G WHERE FlowStage = N'RETURN' AND RowKey LIKE N'XLBT:%')              AS ReturnNgQty,
        (SELECT ISNULL(SUM(AvailableQty), 0) FROM #G WHERE FlowStage = N'STOCK')                                AS StockAvailableQty,
        (SELECT ISNULL(SUM(OnHandQty), 0) FROM #G WHERE FlowStage = N'STOCK')                                   AS StockOnHandQty,
        (SELECT ISNULL(SUM(ReservedQty), 0) FROM #G WHERE FlowStage = N'STOCK')                                 AS StockReservedQty,
        (SELECT ISNULL(SUM(TotalQuantity), 0) FROM dbo.FVN_DeliveryCommandLedger
          WHERE SiteCode = @SiteCode AND OccurredAt >= @TodayStart AND OccurredAt < @TodayEnd)                  AS DeliveredTodayQty,
        /* Number of active FG slots of the site: 0 means the FG area is not configured (stock card must say so, not show 0 pcs). */
        (SELECT COUNT(*) FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode = @SiteCode AND AreaCode = N'FG' AND IsActive = 1) AS FgSlotCount;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '088')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('088', N'Finished-goods shipping flow: workflow status labels, HANG_CHO_GIAO transitions, FG flow grid / summary');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '088';
GO
