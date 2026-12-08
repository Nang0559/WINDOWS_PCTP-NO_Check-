/*
 Migration 219: luong kho thanh pham doc TOAN BO nguon don hang, khong chi snapshot IFS.
 Yeu cau: da ap dung 218 (FVN_Purchase_Order_DB_HD.CustomerNo), 096 (usp_FVN_FgFlow_Grid), 149 (MES.FVN_DeliveryCustomerProfile.DeliveryConfigJson), 152.

 Truoc: usp_FVN_FgFlow_Grid chi doc dbo.FVN_IFSPHIEUGIAOHANG / _SP -> khach dung bang don rieng (TABLE_ORDER: YMVN, HTN...) va
 Giao dac biet (GIAODB) khong co dong ORDER nao, badge "Don giao theo ngay" = 0 du man Phieu giao hang van co don.
 Nay:
 1. MES.usp_FVN_FgFlow_OrderLines (moi, chi doc): ghi them vao #Lines cua Grid
    - TABLE_ORDER: moi profile active co Delivery.OrderTable / OrderTableGiaoDacBiet -> dbo.<bang> (Oder_no, NgayGiao, CUA, Part_no, Part_name, Slgiao)
    - GIAODB: dbo.FVN_Purchase_Order_DB_HD/CT (STATUS NG/OK), khach = HD.CustomerNo (ghi khi upload theo phieu giao hang dang mo, migration 218).
    Header chua gan khach (du lieu cu) van hien o muc Site cho den khi gan bang MES.usp_FVN_GiaoDb_AssignCustomer.
 2. usp_FVN_FgFlow_Grid: goi (1); Src rong 40 ky tu; CustomerNo chi lay CUA thay the cho nguon IFS (hanh vi cu), nguon khac khong lay CUA lam khach.
 Gioi han: tinh trang giao cua dong TABLE_ORDER khop FVN_LUUPHIEUGIAOHANG theo STT = so thu tu trong ngay (dung cho khach nap ca ngay nhu HTN,
 gan dung cho khach nap theo khung gio nhu YMVN). Neu khong khop dong se hien "Chua giao".
 Re-runnable. SQL Server 2016. NOT EXECUTED: viet tu doc code, phai chay thu tren DB co lap.
 Rollback: chay lai phan ALTER PROCEDURE MES.usp_FVN_FgFlow_Grid trong 096 (proc usp_FVN_FgFlow_OrderLines co the de nguyen).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61340, 'Migration 219 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.usp_FVN_FgFlow_Grid', N'P') IS NULL THROW 61341, 'Migration 088/096 (usp_FVN_FgFlow_Grid) must be applied first.', 1;
IF COL_LENGTH(N'MES.FVN_DeliveryCustomerProfile', N'DeliveryConfigJson') IS NULL THROW 61342, 'Migration 149 (DeliveryConfigJson) must be applied first.', 1;
IF COL_LENGTH(N'dbo.FVN_Purchase_Order_DB_HD', N'CustomerNo') IS NULL THROW 61343, 'Migration 218 (GiaoDB CustomerNo) must be applied first.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgFlow_OrderLines', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgFlow_OrderLines AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgFlow_OrderLines
    @SiteCode nvarchar(30),
    @FromDate date,
    @ToDate   date
AS
BEGIN
    SET NOCOUNT ON;
    /* Caller (MES.usp_FVN_FgFlow_Grid) creates #Lines. Read-only on business tables; only INSERTs into the caller's temp table. */
    IF OBJECT_ID(N'tempdb..#Lines') IS NULL THROW 55330, '#Lines must be created by the caller.', 1;

    /* ---- TABLE_ORDER: one own order table per customer profile (Delivery.OrderTable and Delivery.OrderTableGiaoDacBiet).
       A table referenced by both MP and SP profiles is read once. */
    DECLARE @Src TABLE (CustomerNo nvarchar(30) NOT NULL, TableName sysname NOT NULL, PRIMARY KEY (CustomerNo, TableName));
    INSERT @Src (CustomerNo, TableName)
    SELECT DISTINCT p.CustomerNo, LTRIM(RTRIM(t.TableName))
    FROM MES.FVN_DeliveryCustomerProfile p
    CROSS APPLY (VALUES (JSON_VALUE(p.DeliveryConfigJson, N'$.Delivery.OrderTable')),
                        (JSON_VALUE(p.DeliveryConfigJson, N'$.Delivery.OrderTableGiaoDacBiet'))) t(TableName)
    WHERE p.SiteCode = @SiteCode AND p.IsActive = 1 AND p.OrderSource = N'TABLE_ORDER'
      AND NULLIF(LTRIM(RTRIM(t.TableName)), N'') IS NOT NULL
      AND LTRIM(RTRIM(t.TableName)) NOT LIKE N'%[^A-Za-z0-9_]%';

    DECLARE @Customer nvarchar(30), @Table sysname, @Sql nvarchar(max);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT CustomerNo, TableName FROM @Src;
    OPEN c;
    FETCH NEXT FROM c INTO @Customer, @Table;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF OBJECT_ID(N'dbo.' + QUOTENAME(@Table), N'U') IS NOT NULL
        BEGIN
            /* STT = row number over (hour, dock, part, order) of the day, like the delivery form (TableOrderRepo.LoadPhieuTuBangRieng). */
            SET @Sql = N'
            INSERT #Lines (SiteCode, Src, SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY, MAHANG, PartNo, TENHANG, SOLUONG,
                           NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM)
            SELECT @SiteCode, N''TBL:'' + @Customer, o.SourceRowId,
                   CONVERT(nvarchar(20), ROW_NUMBER() OVER (PARTITION BY CAST(o.NgayGiao AS date)
                        ORDER BY CONVERT(varchar(5), o.NgayGiao, 108), o.CUA, o.Part_no, o.Oder_no)),
                   @Customer, o.CUA, o.CUA, NULL, o.Part_no, o.Part_no, o.Part_name, o.Slgiao,
                   CONVERT(varchar(10), o.NgayGiao, 103), CONVERT(varchar(5), o.NgayGiao, 108), N''NG'', NULL, o.Oder_no, NULL
            FROM dbo.' + QUOTENAME(@Table) + N' o
            WHERE o.NgayGiao >= @From AND o.NgayGiao < DATEADD(DAY, 1, CONVERT(datetime, @To));';
            EXEC sys.sp_executesql @Sql,
                 N'@SiteCode nvarchar(30), @Customer nvarchar(30), @From date, @To date',
                 @SiteCode = @SiteCode, @Customer = @Customer, @From = @FromDate, @To = @ToDate;
        END;
        FETCH NEXT FROM c INTO @Customer, @Table;
    END;
    CLOSE c; DEALLOCATE c;

    /* ---- GIAODB (special delivery: NG make-up, goods without IFS / own-table order): FVN_Purchase_Order_DB_HD/CT.
       Customer = HD.CustomerNo, written when the order is uploaded from the open delivery form. Legacy headers without a customer stay NULL (site level).
       Same NG/OK filter as PhieuGiaoDBRepository.BuildDonHangTuUpload. */
    IF OBJECT_ID(N'dbo.FVN_Purchase_Order_DB_CT', N'U') IS NOT NULL AND OBJECT_ID(N'dbo.FVN_Purchase_Order_DB_HD', N'U') IS NOT NULL
        INSERT #Lines (SiteCode, Src, SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY, MAHANG, PartNo, TENHANG, SOLUONG,
                       NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM)
        SELECT d.SiteCode, N'GIAODB', d.ID, CONVERT(nvarchar(20), d.STT), h.CustomerNo, d.CUA, d.TRUYEN, d.NHAMAY,
               d.MAHANG, ISNULL(d.PartNo, d.MAHANG), d.TENHANG, d.SOLUONG,
               CONVERT(varchar(10), COALESCE(d.NGAYGIAO, h.NGAYLAP), 103), d.GIOGIAO,
               CASE WHEN ISNULL(d.STATUS, N'NG') = N'OK' THEN N'OK' ELSE N'NG' END, d.LOT, NULL, NULL
        FROM dbo.FVN_Purchase_Order_DB_CT d
        JOIN dbo.FVN_Purchase_Order_DB_HD h ON h.SiteCode = d.SiteCode AND h.IDP = d.IDP
        WHERE d.SiteCode = @SiteCode AND ISNULL(d.STATUS, N'NG') IN (N'NG', N'OK')
          AND CONVERT(date, COALESCE(d.NGAYGIAO, h.NGAYLAP)) BETWEEN @FromDate AND @ToDate;
END;
GO

ALTER PROCEDURE MES.usp_FVN_FgFlow_Grid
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
           MIN(v.WarehouseName) AS LocationText
    INTO #Fg
    FROM dbo.vFVN_PCTP_SlotInventory v
    JOIN dbo.FVN_InventoryAreaSlot ar
      ON ar.SiteCode = v.SiteCode AND ar.SlotId = v.SlotId AND ar.AreaCode = N'FG' AND ar.IsActive = 1
    WHERE v.SiteCode = @SiteCode AND v.StockState = N'AVAILABLE' AND v.SlotIsActive = 1
    GROUP BY v.SiteCode, v.PartNo, v.MaterialLotId, v.LotNo, v.ManufacturedDate;

    /* ---- IFS delivery order lines (MP + SP snapshots) in the date range.
       The raw text column is aliased NgayGiaoRaw: SQL Server column names are case-insensitive, so keeping NGAYGIAO next to the
       parsed NgayGiao made SELECT l.*, d.NgayGiao INTO #L fail with "Column names in each table must be unique". */
    SELECT x.* INTO #Lines FROM
    (
        SELECT SiteCode, CONVERT(nvarchar(40), N'IFS') AS Src, SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO AS NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG WHERE SiteCode = @SiteCode
        UNION ALL
        SELECT SiteCode, N'IFS_SP', SnapshotRowId, STT, CUSTOMER_NO, CUA, TRUYEN, NHAMAY,
               MAHANG, PartNo, TENHANG, SOLUONG, NGAYGIAO AS NgayGiaoRaw, GIOGIAO, STATUSDOC, LOT, PO_NO, PO_ITEM
        FROM dbo.FVN_IFSPHIEUGIAOHANG_SP WHERE SiteCode = @SiteCode
    ) x;

    /* 219: other order sources (customer own tables TABLE_ORDER + special delivery GIAODB) are appended into #Lines. */
    EXEC MES.usp_FVN_FgFlow_OrderLines @SiteCode = @SiteCode, @FromDate = @FromDate, @ToDate = @ToDate;

    SELECT l.*, d.NgayGiao, g.Hh, g.Mm
    INTO #L
    FROM #Lines l
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(date, l.NgayGiaoRaw, 103), TRY_CONVERT(date, l.NgayGiaoRaw)) AS NgayGiao) d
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
           COALESCE(NULLIF(LTRIM(RTRIM(ld.CUSTOMER_NO)), N''), CASE WHEN ld.Src IN (N'IFS', N'IFS_SP') THEN ld.CUA END), ld.NgayGiao, ld.DueAt, ISNULL(ld.PartNo, ld.MAHANG), ld.TENHANG, ld.LOT,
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
    SELECT h.Id AS HangChoGiaoId, h.DinhDanhPhieuGiao, h.PartNo, pd.LotNo, pd.Quantity,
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

    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, StatusCode, StatusText, FifoState, Warning, HangChoGiaoId)
    SELECT N'FIFO', ISNULL(p.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), p.HangChoGiaoId)), @SiteCode, p.PartNo,
           ip.Description, p.LotNo, p.Quantity,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'Đạt FIFO' ELSE N'Sai thứ tự LOT' END,
           CASE WHEN o.OldestLotNo IS NULL THEN N'OK' ELSE N'VIOLATION' END,
           CASE WHEN o.OldestLotNo IS NOT NULL THEN N'Phải xuất LOT ' + o.OldestLotNo + N' trước LOT ' + p.LotNo END,
           p.HangChoGiaoId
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
    INSERT #Out (FlowStage, RowKey, SiteCode, PartNo, PartDescription, LotNo, Qty, LocationText, StatusCode, StatusText, Warning, HangChoGiaoId)
    SELECT N'QUEUE', ISNULL(h.DinhDanhPhieuGiao, N'HCG:' + CONVERT(nvarchar(20), h.Id)), h.SiteCode, h.PartNo, ip.Description,
           ISNULL(h.LotThung, h.LotGoc), h.SoLuong, f.LocationText, h.TrangThai,
           ISNULL(lb.LabelVi, h.TrangThai) + N' · ' + h.LoaiYeuCauGiao,
           NULL, h.Id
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
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '219')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('219', N'FG flow reads all order sources: TABLE_ORDER own tables + GIAODB, not only IFS snapshot');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '219';
GO
