USE [B7R2_FCC]
GO

/****** Object:  StoredProcedure [dbo].[Usp_Qrcode_Take_LotYMVN2405]    Script Date: 9/8/2026 3:30:27 PM ******/
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO
/*
    FIX 2026-11-30 (Hoàn Thành YMVN):
    - LOT tổng hợp phải là LOT FCC (20 ký tự, lot kho) vì CapNhapKhoYMVN trừ STOCKTP theo LOT này.
      Trước đây dùng LOTHVN = SỐ ORDER trên thẻ Yamaha (vd 00549) => LOT sai.
    - Số lượng dùng SLTEMFCC (SL trong thùng). SLTEMHVN là TỔNG SL ĐẶT (vd 400) lặp lại ở MỌI dòng QR,
      cộng lại sẽ sai (80 dòng x 400 = 32.000).
    - Gộp theo LOT + cộng SL => ngắn gọn, hết lỗi 8152 "String or binary data would be truncated".
    - Tổng SL đọc <> SL giao: không ghi LOT (xóa LOT cũ nếu đã có QR) => không thể Cập nhật kho.
*/

CREATE OR ALTER PROC [dbo].[Usp_Qrcode_Take_LotYMVN2405]       
    @TMPTABLE    nvarchar(100) = N'TMPPHIEUGIAOHANG',       
    @DOCQRTABLE  nvarchar(100) = N'DOCQRCODE',       
    @ISLOAISP    int           = 0       
AS       
BEGIN       
    SET NOCOUNT ON;       
    SET XACT_ABORT ON;

    -- YMVN/HTN have their own configured table families. These identifiers
    -- are intentionally separate from the HVN exact-allocation procedure.
    IF @TMPTABLE IS NULL OR @TMPTABLE NOT IN (
        N'TMPPHIEUGIAOHANG',
        N'TMPPHIEUGIAOHANG_100002',
        N'TMPPHIEUGIAOHANG_100003',
        N'TMPPHIEUGIAOHANG_SP',
        N'SP_TMPPHIEUGIAOHANG'
    )
    BEGIN
        THROW 51201, N'Tên bảng YMVN TMPTABLE không hợp lệ.', 1;
    END;

    IF @DOCQRTABLE IS NULL OR @DOCQRTABLE NOT IN (
        N'DOCQRCODE',
        N'YMVN_DOCQRCODE',
        N'DOCQRCODE_100003',
        N'DOCQRCODE_SP',
        N'SP_DOCQRCODE'
    )
    BEGIN
        THROW 51202, N'Tên bảng YMVN DOCQRTABLE không hợp lệ.', 1;
    END;

    IF @ISLOAISP IS NULL OR @ISLOAISP NOT IN (0, 1)
        THROW 51203, N'Loại phiếu YMVN không hợp lệ.', 1;

    IF @ISLOAISP = 1
       AND (@TMPTABLE <> N'SP_TMPPHIEUGIAOHANG' OR @DOCQRTABLE <> N'SP_DOCQRCODE')
        THROW 51204, N'YMVN SP phải sử dụng đúng cặp bảng SP đã cấu hình.', 1;

    IF @ISLOAISP = 0
       AND (@TMPTABLE = N'SP_TMPPHIEUGIAOHANG' OR @DOCQRTABLE = N'SP_DOCQRCODE')
        THROW 51205, N'Không được dùng bảng SP cho luồng YMVN MP.', 1;

    IF @TMPTABLE = N'TMPPHIEUGIAOHANG_100002' AND @DOCQRTABLE <> N'YMVN_DOCQRCODE'
        THROW 51206, N'Cặp bảng YMVN MP không khớp cấu hình.', 1;

    IF @TMPTABLE = N'TMPPHIEUGIAOHANG_100003' AND @DOCQRTABLE <> N'DOCQRCODE_100003'
        THROW 51207, N'Cặp bảng khách hàng 100003 không khớp cấu hình.', 1;

    -- ── Họ bảng theo khách hàng (CustomerTableConfig) ─────────────────────────
    -- DOCQRCODE / DOCQRCODE_100003 : có TGLUU + STTBAN + GIO  -> CLAIM MODE
    -- YMVN_DOCQRCODE               : KHÔNG có TGLUU           -> LEGACY MODE
    -- SP_DOCQRCODE / SP_TMPPHIEU.. : schema khác hoàn toàn    -> không hỗ trợ
    DECLARE @tmpTbl nvarchar(300) = N'dbo.' + QUOTENAME(@TMPTABLE);
    DECLARE @qrTbl  nvarchar(300) = N'dbo.' + QUOTENAME(@DOCQRTABLE);

    DECLARE @TmpOk bit = CASE WHEN COL_LENGTH(@tmpTbl, N'STT') IS NOT NULL
        AND COL_LENGTH(@tmpTbl, N'MAHANG') IS NOT NULL AND COL_LENGTH(@tmpTbl, N'SOLUONG') IS NOT NULL
        AND COL_LENGTH(@tmpTbl, N'LOT') IS NOT NULL AND COL_LENGTH(@tmpTbl, N'STATUSDOC') IS NOT NULL
        AND COL_LENGTH(@tmpTbl, N'TTPHIEU') IS NOT NULL THEN 1 ELSE 0 END;

    DECLARE @LegacyQrOk bit = CASE WHEN COL_LENGTH(@qrTbl, N'MAHANGFCC') IS NOT NULL
        AND COL_LENGTH(@qrTbl, N'SLTEMHVN') IS NOT NULL AND COL_LENGTH(@qrTbl, N'SLTEMFCC') IS NOT NULL
        AND COL_LENGTH(@qrTbl, N'LOTHVN') IS NOT NULL AND COL_LENGTH(@qrTbl, N'LOTFCC') IS NOT NULL
        AND COL_LENGTH(@qrTbl, N'KETQUA') IS NOT NULL AND COL_LENGTH(@qrTbl, N'STT') IS NOT NULL THEN 1 ELSE 0 END;

    DECLARE @ClaimMode bit = CASE WHEN @TmpOk = 1 AND @LegacyQrOk = 1
        AND COL_LENGTH(@qrTbl, N'TGLUU') IS NOT NULL AND COL_LENGTH(@qrTbl, N'STTBAN') IS NOT NULL
        AND COL_LENGTH(@qrTbl, N'GIO') IS NOT NULL THEN 1 ELSE 0 END;

    IF @TmpOk = 0 OR @LegacyQrOk = 0
        THROW 51213, N'Cặp bảng không có schema được hỗ trợ bởi Usp_Qrcode_Take_LotYMVN2405 (ví dụ SP_DOCQRCODE/SP_TMPPHIEUGIAOHANG có cột khác hẳn).', 1;
    -- Độ dài tối đa (ký tự) của TMP.LOT: COL_LENGTH trả về byte, -1 nếu nvarchar(max).
    DECLARE @lotMaxBytes int = COL_LENGTH(@tmpTbl, N'LOT');
    DECLARE @sql nvarchar(max);

    IF @ClaimMode = 0
    BEGIN
        -- >>> LEGACY-MODE-BEGIN <<< (YMVN_DOCQRCODE: không có TGLUU nên chưa có khóa dòng để claim an toàn)
        -- Giữ nguyên cách chạy theo MAHANG; KHÔNG sửa schema lúc chạy.
        -- Sửa so với bản trước:
        --   * LOT = LOTFCC (LOT kho 20 ký tự), KHÔNG dùng LOTHVN (LOTHVN = số Order trên thẻ Yamaha).
        --   * Số lượng = SLTEMFCC (SL trong thùng); SLTEMHVN là TỔNG SL ĐẶT lặp lại trên mọi dòng.
        --   * Gộp theo LOT và cộng SL => 'LOT-SL,LOT-SL' (đúng định dạng CapNhapKhoYMVN đọc).
        --   * Chỉ ghi LOT khi TỔNG SL đọc = SL giao; lệch thì xóa LOT cũ để không cho Cập nhật kho.
        IF OBJECT_ID('tempdb..#LotTmp')  IS NOT NULL DROP TABLE #LotTmp;
        IF OBJECT_ID('tempdb..#LotRows') IS NOT NULL DROP TABLE #LotRows;
        IF OBJECT_ID('tempdb..#LotAgg')  IS NOT NULL DROP TABLE #LotAgg;

        CREATE TABLE #LotRows (
            STT     int           NOT NULL,
            MAHANG  nvarchar(120) NOT NULL,
            SL_GIAO bigint        NOT NULL
        );

        CREATE TABLE #LotAgg (
            MAHANG   nvarchar(120)  NOT NULL,
            LOT      nvarchar(1000) NOT NULL,
            SL       bigint         NOT NULL,
            FirstStt int            NOT NULL,
            Piece    nvarchar(1100) NOT NULL
        );

        CREATE TABLE #LotTmp (
            MAHANG   nvarchar(120) NOT NULL,
            STT      int           NOT NULL,
            LOT_GHEP nvarchar(max) NULL,
            TONG_SL  bigint        NOT NULL,
            SL_GIAO  bigint        NOT NULL
        );

        -- ── Bước 1: Các dòng phiếu ───────────────────────────────────────────
        SET @sql = N'
        INSERT INTO #LotRows (STT, MAHANG, SL_GIAO)
        SELECT TRY_CAST(t.STT AS int), RTRIM(t.MAHANG), MAX(ISNULL(TRY_CAST(t.SOLUONG AS bigint), 0))
        FROM ' + @tmpTbl + N' t
        WHERE TRY_CAST(t.STT AS int) IS NOT NULL
          AND NULLIF(RTRIM(t.MAHANG), N'''') IS NOT NULL
        GROUP BY TRY_CAST(t.STT AS int), RTRIM(t.MAHANG);';
        EXEC sp_executesql @sql;

        -- ── Bước 2: Gộp QR theo (MAHANG, LOT FCC), cộng SLTEMFCC ──────────────
        -- LOTFCC đã là lot ghép (có dấu phẩy 'LOT-SL,LOT-SL') thì giữ nguyên, không nối thêm '-SL'.
        SET @sql = N'
        INSERT INTO #LotAgg (MAHANG, LOT, SL, FirstStt, Piece)
        SELECT s.MAHANG, s.LOT, s.SL, s.FirstStt,
               CASE WHEN CHARINDEX(N'','', s.LOT) > 0 THEN s.LOT
                    ELSE s.LOT + N''-'' + CONVERT(nvarchar(20), s.SL) END
        FROM (
            SELECT RTRIM(d.MAHANGFCC)         AS MAHANG,
                   LTRIM(RTRIM(d.LOTFCC))     AS LOT,
                   SUM(ISNULL(TRY_CAST(d.SLTEMFCC AS bigint), 0)) AS SL,
                   MIN(ISNULL(TRY_CAST(d.STT AS int), 0))         AS FirstStt
            FROM ' + @qrTbl + N' d
            WHERE NULLIF(LTRIM(RTRIM(d.LOTFCC)), N'''') IS NOT NULL
            GROUP BY RTRIM(d.MAHANGFCC), LTRIM(RTRIM(d.LOTFCC))
        ) s;';
        EXEC sp_executesql @sql;

        -- ── Bước 3: LOT ghép + tổng SL cho từng dòng phiếu ───────────────────
        INSERT INTO #LotTmp (MAHANG, STT, LOT_GHEP, TONG_SL, SL_GIAO)
        SELECT r.MAHANG, r.STT,
               STUFF((
                   SELECT N',' + a.Piece
                   FROM #LotAgg a
                   WHERE a.MAHANG = r.MAHANG
                   ORDER BY a.FirstStt, a.LOT
                   FOR XML PATH(N''), TYPE
               ).value(N'(./text())[1]', N'nvarchar(max)'), 1, 1, N''),
               (SELECT SUM(a.SL) FROM #LotAgg a WHERE a.MAHANG = r.MAHANG),
               r.SL_GIAO
        FROM #LotRows r
        WHERE EXISTS (SELECT 1 FROM #LotAgg a WHERE a.MAHANG = r.MAHANG);

        -- Không cắt ngầm: LOT ghép dài hơn cột TMP.LOT thì báo lỗi rõ ràng (thay cho lỗi 8152).
        IF @lotMaxBytes > 0
           AND EXISTS (SELECT 1 FROM #LotTmp WHERE TONG_SL = SL_GIAO AND LEN(LOT_GHEP) > @lotMaxBytes / 2)
            THROW 51216, N'Chuỗi LOT ghép dài hơn cột LOT của bảng phiếu; cần mở rộng cột LOT hoặc kiểm tra dữ liệu QR.', 1;

        -- ── Bước 4: UPDATE TMPTABLE ──────────────────────────────────────────
        -- Chỉ khi TỔNG SL đọc = SL giao mới ghi LOT. Đọc thiếu/thừa: xóa LOT cũ (nếu có QR)
        -- để dòng này không thể bị Cập nhật kho bằng LOT lỗi thời.
        SET @sql = N'
        UPDATE t
        SET t.LOT       = CASE WHEN l.TONG_SL = l.SL_GIAO AND l.SL_GIAO > 0 THEN l.LOT_GHEP
                               WHEN l.TONG_SL > 0 THEN N''''
                               ELSE t.LOT END,
            t.STATUSDOC = CASE WHEN l.TONG_SL = l.SL_GIAO AND l.SL_GIAO > 0 THEN N''OK'' ELSE N''NG'' END,
            t.TTPHIEU   = CASE WHEN l.TONG_SL = l.SL_GIAO AND l.SL_GIAO > 0 THEN N''DG'' ELSE N'''' END
        FROM ' + @tmpTbl + N' t
        INNER JOIN #LotTmp l ON l.STT = ISNULL(TRY_CAST(t.STT AS int), -1) AND l.MAHANG = RTRIM(t.MAHANG);';
        EXEC sp_executesql @sql;

        -- ── Bước 5: UPDATE DOCQRTABLE (chỉ khi đọc đủ) ───────────────────────
        SET @sql = N'
        UPDATE d
        SET d.KETQUA = N''DG''
        FROM ' + @qrTbl + N' d
        INNER JOIN #LotTmp l ON RTRIM(d.MAHANGFCC) = l.MAHANG
        WHERE l.TONG_SL = l.SL_GIAO AND l.SL_GIAO > 0;';
        EXEC sp_executesql @sql;

        -- ── Bước 6: Kết quả (giữ nguyên tên cột caller đang đọc) ─────────────
        -- TONG_SLHVN giữ tên cũ cho caller, nhưng giá trị là TỔNG SLTEMFCC đã đọc.
        SET @sql = N'
        SELECT
            t.STT, t.MAHANG, t.TENHANG, t.LOT, t.SOLUONG, t.STATUS, t.STATUSDOC,
            ISNULL(l.TONG_SL, 0) AS TONG_SLHVN,
            ISNULL(TRY_CAST(t.SOLUONG AS bigint), 0) AS SL_GIAO,
            CASE WHEN ISNULL(l.TONG_SL, 0) = ISNULL(TRY_CAST(t.SOLUONG AS bigint), 0)
                  AND ISNULL(l.TONG_SL, 0) > 0 THEN 1 ELSE 0 END AS IsOK
        FROM ' + @tmpTbl + N' t
        LEFT JOIN #LotTmp l ON l.STT = ISNULL(TRY_CAST(t.STT AS int), -1) AND l.MAHANG = RTRIM(t.MAHANG)
        ORDER BY t.STT;';
        EXEC sp_executesql @sql;

        DROP TABLE #LotTmp;
        DROP TABLE #LotRows;
        DROP TABLE #LotAgg;

        RETURN;
    END;

    -- >>> CLAIM-MODE-BEGIN <<< (DOCQRCODE / DOCQRCODE_100003: có TGLUU + STTBAN + GIO)
    -- LOT = LOTFCC, SL = SLTEMFCC (xem ghi chú ở nhánh legacy). Điều kiện "đã bắn tem HVN" giữ bằng SLTEMHVN > 0.
    DECLARE @OwnTran bit = 0, @Savepoint bit = 0, @expected int = 0, @affected int = 0;

    BEGIN TRY
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @OwnTran = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION PctpTakeLotYmvn2405;
            SET @Savepoint = 1;
        END;

        -- ── 1. Dòng phiếu cần cấp phát (khóa dòng TMP trong transaction) ──────
        CREATE TABLE #Tmp (
            STT     int           NOT NULL,
            MAHANG  nvarchar(120) NOT NULL,
            SL_GIAO bigint        NOT NULL
        );

        SET @sql = N'
        INSERT INTO #Tmp (STT, MAHANG, SL_GIAO)
        SELECT TRY_CAST(t.STT AS int), RTRIM(t.MAHANG), ISNULL(TRY_CAST(t.SOLUONG AS bigint), 0)
        FROM ' + @tmpTbl + N' t WITH (UPDLOCK, HOLDLOCK)
        WHERE TRY_CAST(t.STT AS int) IS NOT NULL
          AND NULLIF(RTRIM(t.MAHANG), N'''') IS NOT NULL;';
        EXEC sp_executesql @sql;

        -- TMP không có ràng buộc duy nhất trên STT: từ chối thay vì cấp phát mơ hồ.
        IF EXISTS (SELECT 1 FROM #Tmp GROUP BY STT, MAHANG HAVING COUNT(*) > 1)
            THROW 51214, N'Bảng TMP có nhiều dòng trùng (STT, MAHANG); không thể cấp phát QR an toàn.', 1;

        -- ── 2. QR ứng viên: QR tự do, hoặc QR đã thuộc đúng một dòng phiếu này ─
        -- STTBAN = GIO = TMP.STT (cùng ngữ nghĩa với Usp_Qrcode_Take_Lot2405 và
        -- LayLaiLotNo/FIFO validation). TGLUU (rowversion) là khóa dòng QR vì
        -- DOCQR.STT không duy nhất.
        CREATE TABLE #Qr (
            Rid       binary(8)      NOT NULL PRIMARY KEY,
            QSTT      int            NOT NULL,
            MAHANG    nvarchar(120)  NOT NULL,
            SLFCC     bigint         NOT NULL,
            LOT       nvarchar(1000) NOT NULL,
            OrigOwner int            NOT NULL,
            Owner     int            NOT NULL
        );

        SET @sql = N'
        INSERT INTO #Qr (Rid, QSTT, MAHANG, SLFCC, LOT, OrigOwner, Owner)
        SELECT d.TGLUU,
               ISNULL(TRY_CAST(d.STT AS int), 0),
               RTRIM(d.MAHANGFCC),
               ISNULL(TRY_CAST(d.SLTEMFCC AS bigint), 0),
               LTRIM(RTRIM(d.LOTFCC)),
               ISNULL(d.STTBAN, 0),
               ISNULL(d.STTBAN, 0)
        FROM ' + @qrTbl + N' d WITH (UPDLOCK, HOLDLOCK)
        WHERE ISNULL(TRY_CAST(d.SLTEMFCC AS bigint), 0) > 0
          AND ISNULL(TRY_CAST(d.SLTEMHVN AS bigint), 0) > 0
          AND NULLIF(LTRIM(RTRIM(d.LOTFCC)), N'''') IS NOT NULL
          AND RTRIM(d.MAHANGFCC) IN (SELECT MAHANG FROM #Tmp)
          AND (
                ISNULL(d.STTBAN, 0) IN (SELECT STT FROM #Tmp)
             OR (ISNULL(d.STTBAN, 0) = 0
                 AND ISNULL(d.GIO, N'''') = N''''
                 AND ISNULL(d.KETQUA, N'''') <> N''DG'')
              );';
        EXEC sp_executesql @sql;

        -- ── 3. Cấp phát từng dòng phiếu theo thứ tự STT (trong bộ nhớ) ─────────
        CREATE TABLE #Res (
            STT      int           NOT NULL,
            MAHANG   nvarchar(120) NOT NULL,
            LOT_GHEP nvarchar(max) NULL,
            TONG_SL  bigint        NOT NULL,
            SL_GIAO  bigint        NOT NULL,
            IsOK     bit           NOT NULL,
            PRIMARY KEY (STT, MAHANG)
        );
        CREATE TABLE #Pick (Rid binary(8) NOT NULL PRIMARY KEY);

        DECLARE @stt int, @mh nvarchar(120), @need bigint, @avail bigint,
                @claimed bigint, @lot nvarchar(max);

        DECLARE TmpCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT STT, MAHANG, SL_GIAO FROM #Tmp ORDER BY STT, MAHANG;
        OPEN TmpCursor;
        FETCH NEXT FROM TmpCursor INTO @stt, @mh, @need;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            DELETE FROM #Pick;

            SELECT @avail = ISNULL(SUM(SLFCC), 0)
            FROM #Qr
            WHERE MAHANG = @mh AND (Owner = @stt OR Owner = 0);

            IF @need > 0 AND @avail >= @need
            BEGIN
                -- Chỉ tổng hợp khi đã đọc ĐỦ số lượng giao của dòng (@avail >= @need).
                -- Đọc thiếu (vd 150/300) rơi xuống nhánh ELSE: không tạo LOT, không claim QR.
                IF @avail > @need
                    THROW 51215, N'Số lượng QR YMVN đã đọc vượt số lượng giao của dòng phiếu.', 1;

                INSERT INTO #Pick (Rid)
                SELECT Rid
                FROM #Qr
                WHERE MAHANG = @mh AND (Owner = @stt OR Owner = 0);

                UPDATE q SET Owner = 0
                FROM #Qr q
                WHERE q.MAHANG = @mh AND q.Owner = @stt
                  AND NOT EXISTS (SELECT 1 FROM #Pick p WHERE p.Rid = q.Rid);

                UPDATE q SET Owner = @stt
                FROM #Qr q INNER JOIN #Pick p ON p.Rid = q.Rid;

                SELECT @claimed = ISNULL(SUM(SLFCC), 0)
                FROM #Qr WHERE Owner = @stt AND MAHANG = @mh;

                -- LOT ghép = 'LOTFCC-SL,...' gộp theo LOT FCC và cộng SL (định dạng CapNhapKhoYMVN đọc).
                -- LOTFCC đã là lot ghép (có dấu phẩy) thì giữ nguyên.
                SELECT @lot = STUFF((
                    SELECT N',' + g.Piece
                    FROM (
                        SELECT q.LOT AS LOT,
                               MIN(q.QSTT) AS FirstStt,
                               CASE WHEN CHARINDEX(N',', q.LOT) > 0 THEN q.LOT
                                    ELSE q.LOT + N'-' + CONVERT(nvarchar(20), SUM(q.SLFCC)) END AS Piece
                        FROM #Qr q
                        WHERE q.Owner = @stt AND q.MAHANG = @mh
                        GROUP BY q.LOT
                    ) g
                    ORDER BY g.FirstStt, g.LOT
                    FOR XML PATH(N''), TYPE
                ).value(N'(./text())[1]', N'nvarchar(max)'), 1, 1, N'');

                INSERT INTO #Res (STT, MAHANG, LOT_GHEP, TONG_SL, SL_GIAO, IsOK)
                VALUES (@stt, @mh, @lot, @claimed, @need,
                        CASE WHEN @claimed >= @need THEN 1 ELSE 0 END);
            END
            ELSE
            BEGIN
                -- Chưa có QR hoặc đọc chưa đủ SL giao: không tạo LOT, không claim dữ liệu (TONG_SL < SL_GIAO => IsOK=0).
                UPDATE #Qr SET Owner = 0 WHERE MAHANG = @mh AND Owner = @stt;

                INSERT INTO #Res (STT, MAHANG, LOT_GHEP, TONG_SL, SL_GIAO, IsOK)
                VALUES (@stt, @mh, NULL, @avail, @need, 0);
            END;

            FETCH NEXT FROM TmpCursor INTO @stt, @mh, @need;
        END;
        CLOSE TmpCursor;
        DEALLOCATE TmpCursor;

        -- Không cắt ngầm: LOT ghép dài hơn cột TMP.LOT thì hủy toàn bộ (rollback ở CATCH).
        IF @lotMaxBytes > 0
           AND EXISTS (SELECT 1 FROM #Res WHERE IsOK = 1 AND LEN(LOT_GHEP) > @lotMaxBytes / 2)
            THROW 51216, N'Chuỗi LOT ghép dài hơn cột LOT của bảng phiếu; cần mở rộng cột LOT hoặc kiểm tra dữ liệu QR.', 1;

        -- ── 4. Ghi claim vào DOCQR: chỉ các dòng QR thật sự đổi chủ ────────────
        SELECT @expected = COUNT(*) FROM #Qr WHERE Owner <> OrigOwner;

        SET @sql = N'
        UPDATE d
        SET d.KETQUA = CASE WHEN q.Owner > 0 THEN N''DG'' ELSE N''NG'' END,
            d.STTBAN = CASE WHEN q.Owner > 0 THEN q.Owner END,
            d.GIO    = CASE WHEN q.Owner > 0 THEN CONVERT(nvarchar(100), q.Owner) END
        FROM ' + @qrTbl + N' d
        INNER JOIN #Qr q ON q.Rid = d.TGLUU
        WHERE q.Owner <> q.OrigOwner;
        SET @n = @@ROWCOUNT;';
        EXEC sp_executesql @sql, N'@n int OUTPUT', @affected OUTPUT;

        IF @affected <> @expected
            THROW 51212, N'QR đã bị tiến trình khác thay đổi trong lúc cấp phát; hủy toàn bộ.', 1;

        -- ── 5. Ghi kết quả vào TMP ─────────────────────────────────────────────
        -- Đạt: ghi LOT ghép. Không đạt nhưng đã có QR: xóa LOT cũ để không bị Cập nhật kho bằng LOT lỗi thời.
        SET @sql = N'
        UPDATE t
        SET t.LOT       = CASE WHEN NULLIF(r.LOT_GHEP, N'''') IS NOT NULL THEN r.LOT_GHEP
                               WHEN r.TONG_SL > 0 THEN N''''
                               ELSE t.LOT END,
            t.STATUSDOC = CASE WHEN r.IsOK = 1 THEN N''OK'' ELSE N''NG'' END,
            t.TTPHIEU   = CASE WHEN r.IsOK = 1 THEN N''DG'' ELSE N'''' END
        FROM ' + @tmpTbl + N' t
        INNER JOIN #Res r ON r.STT = TRY_CAST(t.STT AS int) AND r.MAHANG = RTRIM(t.MAHANG);';
        EXEC sp_executesql @sql;

        -- ── 6. Kết quả (giữ nguyên các cột caller đang đọc) ────────────────────
        -- TONG_SLHVN giữ tên cũ cho caller, nhưng giá trị là TỔNG SLTEMFCC đã đọc.
        SET @sql = N'
        SELECT t.STT, t.MAHANG, t.TENHANG, t.LOT, t.SOLUONG, t.STATUS, t.STATUSDOC,
               ISNULL(r.TONG_SL, 0) AS TONG_SLHVN,
               ISNULL(TRY_CAST(t.SOLUONG AS bigint), 0) AS SL_GIAO,
               CASE WHEN ISNULL(r.IsOK, 0) = 1 THEN 1 ELSE 0 END AS IsOK
        FROM ' + @tmpTbl + N' t
        LEFT JOIN #Res r ON r.STT = TRY_CAST(t.STT AS int) AND r.MAHANG = RTRIM(t.MAHANG)
        ORDER BY t.STT;';
        EXEC sp_executesql @sql;

        IF @OwnTran = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local', 'TmpCursor') >= 0
        BEGIN
            CLOSE TmpCursor;
            DEALLOCATE TmpCursor;
        END;

        IF @OwnTran = 1 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @Savepoint = 1 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION PctpTakeLotYmvn2405;

        THROW;
    END CATCH;
END
GO