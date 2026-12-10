ALTER PROC [dbo].[Usp_Qrcode_Update_Stock2405]
    @GIOGIAOFCC  NVARCHAR(250) = N'',
    @NHAMAY      NVARCHAR(250) = N'',
    @TMPTABLE    NVARCHAR(128) = N'TMPPHIEUGIAOHANG',
    @DOCQRTABLE  NVARCHAR(128) = N'DOCQRCODE',
    @LOTRESOLUTIONMODE NVARCHAR(20) = N'INPUT',
    @SITECODE    NVARCHAR(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    /*
        ================================================================
        VAI TRÒ (phiên bản sổ cái MES — migration 202)
        ================================================================

        Proc này KIỂM TRA và GHI PHIẾU giao hàng. Proc KHÔNG ghi tồn kho:
          - Không UPDATE STOCKTP.SLCONLAI / SLXUAT / NGAYXUAT (cột SLCONLAI bị
            trigger migration 199 chặn bằng lỗi 59110).
          - Tồn khả dụng đọc từ MES.FVN_InventoryBalance:
                AVAILABLE = SUM(OnHandQty - ReservedQty), StockState = 'AVAILABLE'
            và được khóa UPDLOCK, HOLDLOCK trong transaction giao hàng.
          - Việc trừ tồn (SlotLot + ISSUE trên sổ cái, khóa tham chiếu
            CNK|ngày|giờ|nhà máy|STT|LOT|S<slot>) do tầng ứng dụng thực hiện sau
            khi proc trả #STOK (PhieuKhoRepository.TruKhoAoTuKetQuaSP). Proc cố ý
            không tự ghi ISSUE để không trừ hai lần.

        Cái proc vẫn làm: khóa chống xác nhận trùng, kiểm phiếu đã lưu, kiểm
        LOT/tồn, ghi LUUPHIEUGIAOHANG + LUUDOCQRCODE, đánh dấu TMP = OK, xóa
        DOCQRCODE đã xử lý.

        QUY ƯỚC LOT
        - Định danh LOT vật lý = MES.vw_FVN_FgLotRegister.LOT (khóa SiteCode + LOT); tồn
          của LOT đó = số dư sổ cái theo MES.vw_FVN_FgLotRegister.MaterialLotId.
        - Mọi đầu vào LOT được phân giải qua dbo.ufn_FVN_ResolveMaterialLotId.
        - Chỉ chấp nhận khi resolver trả đúng một MaterialLotId; không tự so prefix trong procedure.
          nhiều LOT thì báo lỗi, không cộng gộp theo tiền tố.
        - LOT chưa có MaterialLotId (chưa có trong sổ cái) bị từ chối với thông báo
          riêng vì không có số tồn đáng tin.

        KẾT QUẢ TRẢ VỀ (giữ nguyên hợp đồng với PhieuKhoRepository)
          1) #STOK : STT, LOT (vật lý), SOLUONG, STATUS  — mỗi (STT, LOT vật lý) một dòng,
                     SOLUONG đã cộng các đoạn LOT-SL cùng LOT.
          2) #STNG : MH, LOT, SLC, SLTK, SLT, STATUS     — lỗi nghiệp vụ.
        Có bất kỳ dòng lỗi nào thì proc rollback phần của mình và không ghi phiếu.
    */

    --------------------------------------------------------------------  
    -- 1. WHITELIST TÊN BẢNG  
    --------------------------------------------------------------------  
    IF @TMPTABLE NOT IN  
    (  
        N'TMPPHIEUGIAOHANG',  
        N'TMPPHIEUGIAOHANG_SP',
        N'TMPPHIEUGIAOHANGDB',
        N'SP_TMPPHIEUGIAOHANG',
        N'TMPPHIEUGIAOHANG_100002',
        N'TMPPHIEUGIAOHANG_100003'  
    )  
    BEGIN  
        RAISERROR(  
            N'Tên bảng TMPTABLE không hợp lệ: %s',  
            16,  
            1,  
            @TMPTABLE  
        );  
        RETURN;  
    END;  
  
    IF @DOCQRTABLE NOT IN  
    (  
        N'DOCQRCODE',  
        N'DOCQRCODE_SP',
        N'DOCQRCODE_DB',
        N'SP_DOCQRCODE',
        N'YMVN_DOCQRCODE',
        N'DOCQRCODE_100002',
        N'DOCQRCODE_100003'  
    )  
    BEGIN  
        RAISERROR(  
            N'Tên bảng DOCQRTABLE không hợp lệ: %s',  
            16,  
            1,  
            @DOCQRTABLE  
        );  
        RETURN;  
    END;  
  
    IF @LOTRESOLUTIONMODE NOT IN (N'INPUT', N'FIFO_SP')
    BEGIN
        RAISERROR(N'LOTRESOLUTIONMODE không hợp lệ: %s', 16, 1, @LOTRESOLUTIONMODE);
        RETURN;
    END;


    --------------------------------------------------------------------
    -- 1b. XÁC ĐỊNH SITE
    --------------------------------------------------------------------
    SET @SITECODE = NULLIF(LTRIM(RTRIM(@SITECODE)), N'');
    IF OBJECT_ID(N'dbo.ufn_FVN_ResolveMaterialLotId', N'FN') IS NULL
        THROW 59301, N'Thiếu dbo.ufn_FVN_ResolveMaterialLotId (migration 129).', 1;
    IF OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance', N'V') IS NULL
        THROW 59302, N'Thiếu MES.vw_FVN_InventoryLotBalance (migration 135).', 1;
    IF @SITECODE IS NULL
    BEGIN
        IF (SELECT COUNT(*) FROM dbo.FVN_PCTPSite WHERE IsActive = 1) = 1
        BEGIN
            SELECT @SITECODE = SiteCode FROM dbo.FVN_PCTPSite WHERE IsActive = 1;
        END
        ELSE
        BEGIN
            THROW 59300, N'Thiếu @SITECODE: có nhiều site đang hoạt động (hoặc không có site nào), không thể tự suy ra site giao hàng.', 1;
        END;
    END;

    --------------------------------------------------------------------
    -- 2. KHAI BÁO BIẾN
    --------------------------------------------------------------------
    DECLARE @sql NVARCHAR(MAX);
    DECLARE @StartedTransaction BIT = 0;
    DECLARE @ErrMH NVARCHAR(60) = NULL;   -- mã hàng đang xử lý khi lỗi nghiệp vụ FIFO_SP
    DECLARE @ErrQty INT = NULL;           -- số lượng cần giao của dòng đó
    DECLARE @ErrTon INT = NULL;           -- tổng tồn khả dụng của mã hàng (chỉ để hiển thị)
    DECLARE @SavepointCreated BIT = 0;

    DECLARE
        @_LOT          NVARCHAR(MAX),
        @STT           INT,
        @MH            NVARCHAR(60),
        @_LOTSL_Tach   NVARCHAR(500),
        @_LOTOK        NVARCHAR(500),
        @_SLOK         INT,
        @_KTPC         INT,
        @PhysCnt       INT,
        @Phys          NVARCHAR(100),
        @MatId         BIGINT,
        @ResolvedPartNo NVARCHAR(100),
        @ResolvedPartCount INT,
        @Avail         INT,
        @LockResource  NVARCHAR(255),
        @LockResult    INT;

    --------------------------------------------------------------------
    -- 3. XÓA TEMP TABLE CŨ
    --------------------------------------------------------------------
    IF OBJECT_ID('TempDb..#TMPUPDATE') IS NOT NULL DROP TABLE #TMPUPDATE;
    IF OBJECT_ID('TempDb..#STOK') IS NOT NULL DROP TABLE #STOK;
    IF OBJECT_ID('TempDb..#STNG') IS NOT NULL DROP TABLE #STNG;
    IF OBJECT_ID('TempDb..#PHIEU') IS NOT NULL DROP TABLE #PHIEU;
    IF OBJECT_ID('TempDb..#GomNhomCheck') IS NOT NULL DROP TABLE #GomNhomCheck;
    IF OBJECT_ID('TempDb..#SplitResult') IS NOT NULL DROP TABLE #SplitResult;

    --------------------------------------------------------------------
    -- 4. TEMP TABLE
    --------------------------------------------------------------------
    CREATE TABLE #TMPUPDATE
    (
        STT           INT,
        MH            NVARCHAR(60),
        LOT           NVARCHAR(MAX),     -- LOT như người dùng nhập; resolver chuẩn hóa và kiểm tra duy nhất
        SOLUONG       INT,
        STATUS        NVARCHAR(50),
        PhysicalLot   NVARCHAR(100),     -- MES.vw_FVN_FgLotRegister.LOT đã phân giải
        MaterialLotId BIGINT             -- khóa sổ cái của LOT vật lý
    );

    CREATE TABLE #STOK
    (
        STT     INT,
        LOT     NVARCHAR(MAX),
        SOLUONG INT,
        STATUS  NVARCHAR(50)
    );

    CREATE TABLE #STNG
    (
        MH       NVARCHAR(100),
        LOT      NVARCHAR(MAX),
        SLCAN    INT,
        SLCO     INT,
        SLTHIEU  INT,
        STATUS   NVARCHAR(500)
    );

    CREATE TABLE #PHIEU
    (
        STT INT,
        LOT NVARCHAR(MAX),
        MH  NVARCHAR(60)
    );

    BEGIN TRY

        -- Tự mở transaction khi gọi trực tiếp; nếu không thì tham gia UnitOfWork của
        -- repository bằng savepoint. Mở trước bước kiểm trùng để các lần xác nhận đồng
        -- thời được tuần tự hóa trước khi đọc/ghi.
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @StartedTransaction = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION UspQrcodeUpdateStock2405;
            SET @SavepointCreated = 1;
        END;

        ----------------------------------------------------------------
        -- 5. NẠP PHIẾU
        ----------------------------------------------------------------
        SET @sql = N'
            INSERT INTO #PHIEU (STT, LOT, MH)
            SELECT STT, LOT, MAHANG
            FROM [' + @TMPTABLE + N']
            WHERE ISNULL(LOT, ) <>    -- chỉ xử lý dòng ĐÃ có LOT (đã thống kê)
              AND (STATUS <> ''OK'' OR STATUS IS NULL);
        ';
        EXEC sp_executesql @sql;

        ----------------------------------------------------------------
        -- Không có phiếu
        ----------------------------------------------------------------
        IF NOT EXISTS (SELECT 1 FROM #PHIEU)
        BEGIN
            IF @StartedTransaction = 1
                COMMIT TRANSACTION;

            SELECT STT, LOT, SOLUONG, STATUS FROM #STOK;
            SELECT MH, LOT, SLCAN AS SLC, SLCO AS SLTK, SLTHIEU AS SLT, STATUS FROM #STNG;
            RETURN;
        END;

        ----------------------------------------------------------------
        -- 6. DUYỆT PHIẾU
        ----------------------------------------------------------------
        DECLARE PGH CURSOR LOCAL FAST_FORWARD FOR
            SELECT STT, LOT, MH FROM #PHIEU;

        OPEN PGH;
        FETCH NEXT FROM PGH INTO @STT, @_LOT, @MH;

        WHILE @@FETCH_STATUS = 0
        BEGIN
            DECLARE @DaTon BIT = 0;

            DECLARE @CheckResult TABLE
            (
                Found INT
            );

            ------------------------------------------------------------
            -- 6.1. Serialize the complete delivery identity before checking for
            -- an existing confirmation. The lock is transaction-owned and therefore
            -- remains held through STOCKTP, ledger, and pending-delivery writes.
            ------------------------------------------------------------
            SET @LockResource = NULL;
            SET @sql = N'
                SELECT @Resource =
                    N''PCTP_DELIVERY:'' +
                    CONVERT(NVARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                        UPPER(RTRIM(ISNULL(MAHANG, N''''))), N''|'',
                        ISNULL(CONVERT(NVARCHAR(10), CAST(NGAYGIAO AS DATE), 23), N''''), N''|'',
                        UPPER(RTRIM(ISNULL(CUA, N''''))), N''|'',
                        UPPER(RTRIM(ISNULL(TRUYEN, N''''))), N''|'',
                        ISNULL(CONVERT(NVARCHAR(20), SOLUONG), N''''), N''|'',
                        UPPER(RTRIM(ISNULL(GIOGIAO, N''''))), N''|'',
                        UPPER(RTRIM(LEFT(ISNULL(@NHAMAY, N''''), 50)))
                    )), 2)
                FROM [' + @TMPTABLE + N']
                WHERE STT = @STT;';

            EXEC sp_executesql
                @sql,
                N'@STT INT, @NHAMAY NVARCHAR(250), @Resource NVARCHAR(255) OUTPUT',
                @STT = @STT,
                @NHAMAY = @NHAMAY,
                @Resource = @LockResource OUTPUT;

            IF @LockResource IS NULL
                RAISERROR(N'Không tạo được khóa chống xác nhận giao hàng trùng.', 16, 1);

            EXEC @LockResult = sys.sp_getapplock
                @Resource = @LockResource,
                @LockMode = N'Exclusive',
                @LockOwner = N'Transaction',
                @LockTimeout = 10000;

            IF @LockResult < 0
                RAISERROR(N'Không lấy được khóa xác nhận giao hàng; vui lòng thử lại.', 16, 1);

            ------------------------------------------------------------
            -- 6.1. KIỂM TRA PHIẾU ĐÃ LƯU
            ------------------------------------------------------------
            SET @sql = N'  
                SELECT TOP 1 1  
                FROM [' + @TMPTABLE + N'] tmp  
                INNER JOIN LUUPHIEUGIAOHANG luu  
                    ON RTRIM(luu.MAHANG) =  
                       RTRIM(tmp.MAHANG)  
  
                   AND CAST(luu.NGAYGIAO AS DATE) =  
                       CAST(tmp.NGAYGIAO AS DATE)  
  
                   AND RTRIM(luu.CUA) =  
                       RTRIM(tmp.CUA)  
  
                   AND RTRIM(luu.TRUYEN) =  
                       RTRIM(tmp.TRUYEN)  
  
                   AND luu.SOLUONG =  
                       tmp.SOLUONG  
  
                   AND RTRIM(luu.GIOGIAO) =  
                       RTRIM(tmp.GIOGIAO)  
  
                   AND RTRIM(luu.NHAMAY) =  
                       RTRIM(LEFT(@NHAMAY, 50))  
  
                WHERE tmp.STT = @STT;  
            ';  
  
            INSERT INTO @CheckResult  
            EXEC sp_executesql  
                @sql,  
                N'@NHAMAY NVARCHAR(250), @STT INT',  
                @NHAMAY,  
                @STT;  
  
            IF EXISTS (SELECT 1 FROM @CheckResult)  
                SET @DaTon = 1;  
  
            DELETE FROM @CheckResult;  
  
            ------------------------------------------------------------  
            -- 6.2. ĐÃ TỒN TẠI  
            ------------------------------------------------------------  
            IF @DaTon = 1  
            BEGIN  
                INSERT INTO #STNG  
                (  
                    MH,  
                    LOT,  
                    SLCAN,  
                    SLCO,  
                    SLTHIEU,  
                    STATUS  
                )  
                VALUES  
                (  
                    @MH,  
                    @_LOT,  
               0,  
                    0,  
                    0,  
                    N'Mã hàng này đã được lưu trước đó!'  
                );  
            END  
            ELSE  
            BEGIN  
  
                --------------------------------------------------------  


                --------------------------------------------------------

                --------------------------------------------------------
                -- 6.2a. FIFO_SP: chọn một LOT vật lý đủ tồn (theo sổ cái) trong cùng transaction.
                -- Lưu ý: #PHIEU chỉ nạp dòng đã có LOT nên nhánh này hiện không chạy; giữ lại
                -- để không đổi hợp đồng của @LOTRESOLUTIONMODE.
                --------------------------------------------------------
                IF @LOTRESOLUTIONMODE = N'FIFO_SP' AND ISNULL(@_LOT, N'') = N''
                BEGIN
                    DECLARE @FifoLot NVARCHAR(500) = NULL;
                    DECLARE @FifoQty INT = NULL;

                    SET @sql = N'
                        SELECT @Qty = TRY_CONVERT(INT, SOLUONG)
                        FROM [' + @TMPTABLE + N'] WITH (UPDLOCK, HOLDLOCK)
                        WHERE STT = @STT
                          AND (STATUS <> ''OK'' OR STATUS IS NULL);';

                    EXEC sp_executesql @sql,
                        N'@STT INT, @Qty INT OUTPUT',
                        @STT = @STT, @Qty = @FifoQty OUTPUT;

                    IF @FifoQty IS NULL OR @FifoQty <= 0
                    BEGIN
                        SET @ErrMH = @MH;
                        SET @ErrQty = @FifoQty;
                        THROW 51035, N'Số lượng giao SP phải lớn hơn 0.', 1;
                    END;

                    SELECT TOP (1) @FifoLot = s.LOT
                    FROM MES.vw_FVN_FgLotRegister s
                    INNER JOIN MES.vw_FVN_InventoryLotBalance lotFifo
                        ON lotFifo.SiteCode = s.SiteCode
                       AND lotFifo.PartNo = s.PART
                       AND lotFifo.MaterialLotId = s.MaterialLotId
                    CROSS APPLY
                    (
                        SELECT SUM(b.OnHandQty - b.ReservedQty) AS AvailQty
                        FROM MES.FVN_InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
                        WHERE b.SiteCode = s.SiteCode
                          AND b.MaterialLotId = s.MaterialLotId
                          AND b.StockState = N'AVAILABLE'
                    ) a
                    WHERE s.SiteCode = @SITECODE
                      AND s.MaterialLotId IS NOT NULL
                      AND COALESCE(NULLIF(LTRIM(RTRIM(s.SP)), N''), NULLIF(LTRIM(RTRIM(s.PART)), N'')) = LTRIM(RTRIM(@MH))
                      AND ISNULL(a.AvailQty, 0) >= @FifoQty
                    ORDER BY MES.ufn_FVN_FgLotFifoKey(s.LOT) ASC, lotFifo.LotNo ASC, lotFifo.MaterialLotId ASC;

                    IF @FifoLot IS NULL
                    BEGIN
                        SET @ErrMH = @MH;
                        SET @ErrQty = @FifoQty;
                        THROW 51036, N'Không tìm được một LOT FIFO đủ tồn theo sổ cái MES cho mã hàng SP (cần đủ trong MỘT LOT).', 1;
                    END;

                    SET @_LOT = @FifoLot + N'-' + CONVERT(NVARCHAR(20), @FifoQty);
                    DECLARE @FifoTmpRows INT = 0;
                    SET @sql = N'UPDATE [' + @TMPTABLE + N'] SET LOT=@Lot
                                 WHERE STT=@STT AND (STATUS <> ''OK'' OR STATUS IS NULL);
                                 SET @Rows = @@ROWCOUNT;';
                    EXEC sp_executesql @sql,
                        N'@STT INT, @Lot NVARCHAR(500), @Rows INT OUTPUT',
                        @STT = @STT, @Lot = @FifoLot, @Rows = @FifoTmpRows OUTPUT;
                    IF @FifoTmpRows <> 1
                        THROW 51037, N'Phiếu TMP đã thay đổi; không thể gán LOT FIFO.', 1;
                END;

                --------------------------------------------------------
                -- 6.3. TÁCH LOT-SL
                --------------------------------------------------------
                IF OBJECT_ID('TempDb..#SplitResult') IS NOT NULL
                    DROP TABLE #SplitResult;

                CREATE TABLE #SplitResult
                (
                    LotTach NVARCHAR(500)
                );

                INSERT INTO #SplitResult
                SELECT *
                FROM dbo.Split(@_LOT, ',');

                DECLARE LOT_IN_PGH CURSOR LOCAL FAST_FORWARD FOR
                    SELECT LotTach FROM #SplitResult;

                OPEN LOT_IN_PGH;
                FETCH NEXT FROM LOT_IN_PGH INTO @_LOTSL_Tach;

                WHILE @@FETCH_STATUS = 0
                BEGIN
                    ----------------------------------------------------
                    -- 6.4. TÁCH LOT-SL
                    ----------------------------------------------------
                    SET @_KTPC = CHARINDEX('-', @_LOTSL_Tach);

                    IF @_KTPC > 1
                    BEGIN
                        SET @_LOTOK = SUBSTRING(@_LOTSL_Tach, 1, @_KTPC - 1);
                        SET @_SLOK = TRY_CAST(RIGHT(@_LOTSL_Tach, LEN(@_LOTSL_Tach) - @_KTPC) AS INT);

                        IF @_SLOK IS NULL OR @_SLOK <= 0
                        BEGIN
                            INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                            VALUES (@MH, @_LOTSL_Tach, 0, 0, 0,
                                    N'Số lượng trong chuỗi LOT-SL không hợp lệ');
                        END
                        ELSE
                        BEGIN
                            ------------------------------------------------
                            -- 6.5. PHÂN GIẢI LOT VẬT LÝ (FVN_STOCKTP) -> MaterialLotId
                            ------------------------------------------------
                            SET @PhysCnt = 0;
                            SET @Phys = NULL;
                            SET @MatId = NULL;
                            SET @Avail = 0;

                            SET @ResolvedPartNo = NULL;
                            SET @ResolvedPartCount = 0;
                            SET @PhysCnt = 0;

                            SELECT @ResolvedPartCount = COUNT(DISTINCT s.PART),
                                   @ResolvedPartNo = MAX(s.PART)
                            FROM MES.vw_FVN_FgLotRegister s
                            WHERE s.SiteCode = @SITECODE
                              AND COALESCE(NULLIF(LTRIM(RTRIM(s.SP)), N''), NULLIF(LTRIM(RTRIM(s.PART)), N'')) = LTRIM(RTRIM(@MH));

                            IF @ResolvedPartCount = 1
                            BEGIN
                                SET @MatId = dbo.ufn_FVN_ResolveMaterialLotId(@SITECODE, @ResolvedPartNo, @_LOTOK, 1);
                                IF @MatId IS NULL
                                BEGIN
                                    -- Resolver returned NULL: not found or legacy key is ambiguous. Never guess a physical LOT.
                                    SET @PhysCnt = 2;
                                END
                                ELSE
                                BEGIN
                                    SELECT @PhysCnt = COUNT(DISTINCT s.MaterialLotId),
                                           @Phys = MAX(RTRIM(s.LOT))
                                    FROM MES.vw_FVN_FgLotRegister s
                                    WHERE s.SiteCode = @SITECODE
                                      AND s.PART = @ResolvedPartNo
                                      AND s.MaterialLotId = @MatId;
                                END;
                            END
                            ELSE IF @ResolvedPartCount > 1
                                SET @PhysCnt = 2; -- one delivery code resolves to multiple IFS PartNo values

                            IF @PhysCnt = 0
                            BEGIN
                                INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                                VALUES (@MH, @_LOTOK, @_SLOK, 0, @_SLOK,
                                        N'Không tồn tại LOT trong STOCKTP');
                            END
                            ELSE IF @PhysCnt > 1
                            BEGIN
                                INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                                VALUES (@MH, @_LOTOK, @_SLOK, 0, @_SLOK,
                                        N'LOT không được phân giải duy nhất theo PartNo + MaterialLotId (không tồn tại hoặc mơ hồ); vui lòng kiểm tra mã hàng và LOT đầy đủ');
                            END
                            ELSE IF @MatId IS NULL
                            BEGIN
                                INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                                VALUES (@MH, @Phys, @_SLOK, 0, @_SLOK,
                                        N'LOT chưa có MaterialLotId trong sổ cái MES; không có số tồn để kiểm tra');
                            END
                            ELSE
                            BEGIN
                                -- Tồn khả dụng theo sổ cái; khóa UPDLOCK đến hết transaction.
                                SELECT @Avail = CONVERT(INT, FLOOR(ISNULL(SUM(b.OnHandQty - b.ReservedQty), 0)))
                                FROM MES.FVN_InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
                                WHERE b.SiteCode = @SITECODE
                                  AND b.MaterialLotId = @MatId
                                  AND b.StockState = N'AVAILABLE';

                                IF @Avail >= @_SLOK
                                BEGIN
                                    INSERT INTO #TMPUPDATE (STT, MH, LOT, SOLUONG, STATUS, PhysicalLot, MaterialLotId)
                                    VALUES (@STT, @MH, @_LOTOK, @_SLOK, 'OK', @Phys, @MatId);
                                END
                                ELSE
                                BEGIN
                                    INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                                    VALUES (@MH, @_LOTOK, @_SLOK, @Avail, @_SLOK - @Avail,
                                            N'Không đủ tồn kho ban đầu');
                                END;
                            END;
                        END;
                    END
                    ELSE
                    BEGIN
                        INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
                        VALUES (@MH, @_LOTSL_Tach, 0, 0, 0,
                                N'Định dạng chuỗi LOT-SL không hợp lệ');
                    END;

                    FETCH NEXT FROM LOT_IN_PGH INTO @_LOTSL_Tach;
                END;

                CLOSE LOT_IN_PGH;
                DEALLOCATE LOT_IN_PGH;
            END;

            FETCH NEXT FROM PGH INTO @STT, @_LOT, @MH;
        END;

        CLOSE PGH;
        DEALLOCATE PGH;

        ----------------------------------------------------------------
        -- 7. KIỂM TRA TỔNG SL CẦN GIAO THEO LOT VẬT LÝ (nhiều dòng phiếu cùng LOT)
        ----------------------------------------------------------------
        IF EXISTS (SELECT 1 FROM #TMPUPDATE WHERE STATUS = 'OK')
        BEGIN
            SELECT
                T.MH,
                T.PhysicalLot,
                T.MaterialLotId,
                SUM(T.SOLUONG) AS TONG_CAN_GIAO
            INTO #GomNhomCheck
            FROM #TMPUPDATE T
            WHERE T.STATUS = 'OK'
              AND NOT EXISTS
              (
                  SELECT 1
                  FROM #STNG E
                  WHERE RTRIM(E.MH) = RTRIM(T.MH)
                    AND RTRIM(E.LOT) = RTRIM(T.LOT)
              )
            GROUP BY T.MH, T.PhysicalLot, T.MaterialLotId;

            INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
            SELECT
                G.MH,
                G.PhysicalLot,
                G.TONG_CAN_GIAO,
                X.AvailQty,
                G.TONG_CAN_GIAO - X.AvailQty,
                N'Không đủ tồn kho (kiểm tra lần 2)'
            FROM #GomNhomCheck G
            CROSS APPLY
            (
                SELECT CONVERT(INT, FLOOR(ISNULL(SUM(b.OnHandQty - b.ReservedQty), 0))) AS AvailQty
                FROM MES.FVN_InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
                WHERE b.SiteCode = @SITECODE
                  AND b.MaterialLotId = G.MaterialLotId
                  AND b.StockState = N'AVAILABLE'
            ) X
            WHERE X.AvailQty < G.TONG_CAN_GIAO;

            DROP TABLE #GomNhomCheck;
        END;

        ----------------------------------------------------------------
        -- 8. CÓ LỖI -> KHÔNG GHI PHIẾU
        ----------------------------------------------------------------
        IF EXISTS (SELECT 1 FROM #STNG)
        BEGIN
            SELECT STT, LOT, SOLUONG, STATUS FROM #STOK;
            SELECT MH, LOT, SLCAN AS SLC, SLCO AS SLTK, SLTHIEU AS SLT, STATUS FROM #STNG;

            -- Roll back this procedure's work before returning business errors.
            -- Rollback phần việc của proc trước khi trả lỗi nghiệp vụ. Transaction bên
            -- ngoài đã "doomed" thì bên gọi phải tự rollback.
            IF @StartedTransaction = 1
                ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 AND @SavepointCreated = 1
                ROLLBACK TRANSACTION UspQrcodeUpdateStock2405;
            ELSE IF XACT_STATE() = -1
                THROW 51034, N'Giao dịch bên ngoài đã ở trạng thái không thể commit; bên gọi phải ROLLBACK transaction.', 1;

            RETURN;
        END;

        ----------------------------------------------------------------
        -- 9. KHÔNG CÓ DÒNG HỢP LỆ (-- No stock rows are eligible)
        -- (Bản cũ lọc "STT NOT IN (SELECT STT FROM #STNG)" nhưng #STNG không có cột STT nên
        --  STT bị gắn vào #TMPUPDATE ngoài; tới đây #STNG chắc chắn rỗng nên bỏ lọc.)
        ----------------------------------------------------------------
        IF NOT EXISTS (SELECT 1 FROM #TMPUPDATE WHERE STATUS = 'OK')
        BEGIN
            SELECT STT, LOT, SOLUONG, STATUS FROM #STOK;
            SELECT MH, LOT, SLCAN AS SLC, SLCO AS SLTK, SLTHIEU AS SLT, STATUS FROM #STNG;

            -- No stock rows are eligible: release this invocation's savepoint
            -- and transaction-owned application locks before returning.
            IF @StartedTransaction = 1
                ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 AND @SavepointCreated = 1
                ROLLBACK TRANSACTION UspQrcodeUpdateStock2405;
            ELSE IF XACT_STATE() = -1
                THROW 51034, N'Giao dịch bên ngoài đã ở trạng thái không thể commit; bên gọi phải ROLLBACK transaction.', 1;

            RETURN;
        END;

        ----------------------------------------------------------------
        -- 10. KẾT QUẢ XUẤT: mỗi (STT, LOT vật lý) một dòng, cộng dồn số lượng.
        -- KHÔNG ghi tồn ở đây. Tầng ứng dụng trừ SlotLot và ghi ISSUE lên sổ cái.
        -- (Bản cũ chỉ trả đoạn LOT-SL đầu tiên của mỗi STT dù đã trừ tất cả các đoạn.)
        ----------------------------------------------------------------
        INSERT INTO #STOK (STT, LOT, SOLUONG, STATUS)
        SELECT T.STT, T.PhysicalLot, SUM(T.SOLUONG), 'OK'
        FROM #TMPUPDATE T
        WHERE T.STATUS = 'OK'
        GROUP BY T.STT, T.PhysicalLot;

        ----------------------------------------------------------------  
        -- 12. LƯU LUUPHIEUGIAOHANG  
        ----------------------------------------------------------------  
        IF EXISTS  
        (  
            SELECT 1  
            FROM #STOK  
            WHERE STATUS = 'OK'  
        )  
        BEGIN  
  
            -- PO_NO / PO_ITEM: chi sao chep khi bang TMP cua khach hang co cot nay
            -- (HVN MP/SP, 100003). Tranh mat PO trong ledger ma khong vo bang khong co cot.
            DECLARE @LuuPoCols NVARCHAR(100) = N'', @LuuPoSel NVARCHAR(200) = N'';
            DECLARE @LuuNoteCols NVARCHAR(20) = N'', @LuuNoteSel NVARCHAR(50) = N'';
            -- Note: chi sao chep khi CA bang TMP cua khach hang va LUUPHIEUGIAOHANG deu co cot Note
            -- (tranh vo proc o bang TMP chua co cot nay).
            IF COL_LENGTH(N'dbo.' + @TMPTABLE, N'Note') IS NOT NULL
               AND COL_LENGTH(N'dbo.LUUPHIEUGIAOHANG', N'Note') IS NOT NULL
                SELECT @LuuNoteCols = N', Note', @LuuNoteSel = N', LEFT(tmp.Note, 250)';
            IF COL_LENGTH(N'dbo.' + @TMPTABLE, N'PO_NO') IS NOT NULL
                SELECT @LuuPoCols += N', PO_NO', @LuuPoSel += N', LEFT(tmp.PO_NO, 50)';
            IF COL_LENGTH(N'dbo.' + @TMPTABLE, N'PO_ITEM') IS NOT NULL
                SELECT @LuuPoCols += N', PO_ITEM', @LuuPoSel += N', LEFT(tmp.PO_ITEM, 50)';

            SET @sql = N'  
                INSERT INTO LUUPHIEUGIAOHANG  
                (  
                    STT,  
                    CUA,  
                    TRUYEN,  
                    MAHANG,  
                    TENHANG,  
                    LOT,  
                    DV,  
                    SOLUONG,  
                    NGAYGIAO,  
                    GIOGIAO,  
                    STATUS,  
                    TTPHIEU,  
                    NHAMAY,  
                    GIOGIAOFCC,  
                    HOP,  
                    STATUSDOC' + @LuuNoteCols + @LuuPoCols + N'  
                )  
                SELECT  
                    tmp.STT,  
                    LEFT(tmp.CUA, 50),  
                    LEFT(tmp.TRUYEN, 50),  
                    LEFT(tmp.MAHANG, 50),  
                    LEFT(tmp.TENHANG, 60),  
                    LEFT(tmp.LOT, 500),  
                    LEFT(tmp.DV, 50),  
                    tmp.SOLUONG,  
                    tmp.NGAYGIAO,  
                    LEFT(tmp.GIOGIAO, 50),  
                    ''OK'',  
                    LEFT(tmp.TTPHIEU, 50),  
                    LEFT(@NHAMAY, 60),  
                    LEFT(@GIOGIAOFCC, 50),  
                    LEFT(tmp.HOP, 50),  
                    LEFT(tmp.STATUSDOC, 50)' + @LuuNoteSel + @LuuPoSel + N'  
                FROM [' + @TMPTABLE + N'] tmp  
                WHERE tmp.STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                );  
            ';  
  
            EXEC sp_executesql  
                @sql,  
                N'@NHAMAY NVARCHAR(250),  
                  @GIOGIAOFCC NVARCHAR(250)',  
                @NHAMAY,  
                @GIOGIAOFCC;  
  
            ----------------------------------------------------------------  
            -- 13. LƯU LUUDOCQRCODE  
            ----------------------------------------------------------------  
            SET @sql = N'  
                INSERT INTO LUUDOCQRCODE  
                (  
                    LOTFCC,  
                    MAHANGFCC,  
                    SLTEMFCC,  
                    LOTHVN,  
                    MAHANGHVN,  
                    SLTEMHVN,  
                    STATUS,  
                    MAFCC,  
                    STT,  
                    KETQUA,  
                    NGAYXUAT,  
                    GIOXUAT,  
                    NHAMAY  
                )  
                SELECT  
                    LEFT(DQ.LOTFCC, 500),  
                    LEFT(DQ.MAHANGFCC, 60),  
                   DQ.SLTEMFCC,  
                    LEFT(DQ.LOTHVN, 500),  
                    LEFT(DQ.MAHANGHVN, 60),  
                    DQ.SLTEMHVN,  
                    DQ.STATUS,  
                    LEFT(DQ.MAFCC, 50),  
                    DQ.STT,  
                    LEFT(DQ.KETQUA, 30),  
                    PG.NGAYGIAO,  
                    LEFT(@GIOGIAOFCC, 30),  
                    LEFT(@NHAMAY, 60)  
                FROM [' + @DOCQRTABLE + N'] DQ  
                INNER JOIN [' + @TMPTABLE + N'] PG  
                    ON PG.STT =  
                       TRY_CAST(DQ.GIO AS INT)  
                WHERE PG.STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                )  
                  AND ISNULL(DQ.GIO, '''') <> '''';  
  
                INSERT INTO LUUDOCQRCODE  
                (  
                    LOTFCC,  
                    MAHANGFCC,  
                    SLTEMFCC,  
                    LOTHVN,  
                    MAHANGHVN,  
                    SLTEMHVN,  
                    STATUS,  
                    MAFCC,  
                    STT,  
                    KETQUA,  
                    NGAYXUAT,  
                    GIOXUAT,  
                    NHAMAY  
                )  
                SELECT  
                    LEFT(DQ.LOTFCC, 500),  
                    LEFT(DQ.MAHANGFCC, 60),  
                    DQ.SLTEMFCC,  
                    LEFT(DQ.LOTHVN, 500),  
                    LEFT(DQ.MAHANGHVN, 60),  
                    DQ.SLTEMHVN,  
                    DQ.STATUS,  
                    LEFT(DQ.MAFCC, 50),  
                    DQ.STT,  
                    LEFT(DQ.KETQUA, 30),  
                    PG.NGAYGIAO,  
                    LEFT(@GIOGIAOFCC, 30),  
                    LEFT(@NHAMAY, 60)  
                FROM [' + @DOCQRTABLE + N'] DQ  
                INNER JOIN [' + @TMPTABLE + N'] PG  
                    ON RTRIM(DQ.MAHANGFCC) =  
                       RTRIM(PG.MAHANG)  
                WHERE PG.STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                )  
                  AND ISNULL(DQ.GIO, '''') = '''';  
            ';  
  
            EXEC sp_executesql  
                @sql,  
                N'  
                  @GIOGIAOFCC NVARCHAR(250),  
                  @NHAMAY NVARCHAR(250)',  
                @GIOGIAOFCC,  
                @NHAMAY;  
  
            ----------------------------------------------------------------  
            -- 14. UPDATE TMP STATUS  
            ----------------------------------------------------------------  
            SET @sql = N'  
                UPDATE [' + @TMPTABLE + N']  
                SET STATUS = ''OK''  
                WHERE STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                );  
            ';  
  
            EXEC sp_executesql @sql;  
  
            ----------------------------------------------------------------  
            -- 15. DELETE DOCQRCODE ĐÃ XỬ LÝ  
            ----------------------------------------------------------------  
            SET @sql = N'  
                DELETE DQ  
                FROM [' + @DOCQRTABLE + N'] DQ  
                INNER JOIN [' + @TMPTABLE + N'] PG  
                    ON PG.STT =  
                       TRY_CAST(DQ.GIO AS INT)  
                WHERE PG.STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                )  
                  AND ISNULL(DQ.GIO, '''') <> '''';  
  
                DELETE DQ  
                FROM [' + @DOCQRTABLE + N'] DQ  
                INNER JOIN [' + @TMPTABLE + N'] PG  
                    ON RTRIM(DQ.MAHANGFCC) =  
                       RTRIM(PG.MAHANG)  
                WHERE PG.STT IN  
                (  
                    SELECT STT  
                    FROM #STOK  
                    WHERE STATUS = ''OK''  
                )  
                  AND ISNULL(DQ.GIO, '''') = '''';  
            ';  
  
            EXEC sp_executesql @sql;  
  
            ----------------------------------------------------------------
            -- 16. ORDER TABLE DELIVERY STATE
            ----------------------------------------------------------------
            -- Deliberately do not update Purchase_Order_HTN/YMVN here.
            -- The application finalizes each successful TMP row inside the
            -- same UnitOfWork by building OrderLineKey from PO_NO + MAHANG
            -- + NGAYGIAO/GIOGIAO and calling OrderTableSql.MarkDelivered.
            -- Keeping this update in one place avoids a second, weaker key
            -- interpretation in SQL (especially legacy hour-only GIOGIAO).
  
  
        END;  
  

        ----------------------------------------------------------------
        -- 18. COMMIT
        ----------------------------------------------------------------
        -- Chỉ commit transaction do chính proc mở. Nếu bên gọi sở hữu transaction thì
        -- để bên gọi commit/rollback (và trừ SlotLot + ISSUE sổ cái trong cùng transaction).
        IF @StartedTransaction = 1
            COMMIT TRANSACTION;

    END TRY
    BEGIN CATCH

        IF @@TRANCOUNT > 0
        BEGIN
            IF @StartedTransaction = 1
                ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 AND @SavepointCreated = 1
                ROLLBACK TRANSACTION UspQrcodeUpdateStock2405;
            ELSE IF XACT_STATE() = -1
                THROW; -- the caller must roll back the doomed outer transaction
        END;

        IF CURSOR_STATUS('local', 'LOT_IN_PGH') >= 0
        BEGIN
            CLOSE LOT_IN_PGH;
            DEALLOCATE LOT_IN_PGH;
        END;

        IF CURSOR_STATUS('local', 'PGH') >= 0
        BEGIN
            CLOSE PGH;
            DEALLOCATE PGH;
        END;

        IF @ErrMH IS NOT NULL
        BEGIN
            -- Tổng tồn khả dụng của mã hàng theo sổ cái (chỉ để hiển thị trong thông báo lỗi).
            SELECT @ErrTon = CONVERT(INT, FLOOR(ISNULL(SUM(b.OnHandQty - b.ReservedQty), 0)))
            FROM MES.vw_FVN_FgLotRegister s
            INNER JOIN MES.FVN_InventoryBalance b
                ON b.SiteCode = s.SiteCode
               AND b.MaterialLotId = s.MaterialLotId
               AND b.StockState = N'AVAILABLE'
            WHERE s.SiteCode = @SITECODE
              AND COALESCE(NULLIF(LTRIM(RTRIM(s.SP)), N''), NULLIF(LTRIM(RTRIM(s.PART)), N'')) = LTRIM(RTRIM(@ErrMH))
              AND b.OnHandQty > b.ReservedQty;
        END;

        INSERT INTO #STNG (MH, LOT, SLCAN, SLCO, SLTHIEU, STATUS)
        VALUES
        (
            ISNULL(@ErrMH, N'SYSTEM ERROR'),
            CASE WHEN @ErrMH IS NOT NULL
                 THEN N'(chưa chọn được LOT)'
                 ELSE N'Line ' + CAST(ERROR_LINE() AS NVARCHAR(10)) END,
            ISNULL(@ErrQty, 0),
            ISNULL(@ErrTon, 0),
            CASE WHEN @ErrMH IS NOT NULL AND ISNULL(@ErrQty, 0) > ISNULL(@ErrTon, 0)
                 THEN @ErrQty - ISNULL(@ErrTon, 0) ELSE 0 END,
            LEFT(N'Lỗi dòng ' + CAST(ERROR_LINE() AS NVARCHAR(10)) + N': ' + ERROR_MESSAGE(), 500)
        );

    END CATCH;

    --------------------------------------------------------------------
    -- 19. TRẢ KẾT QUẢ
    --------------------------------------------------------------------
    SELECT STT, LOT, SOLUONG, STATUS FROM #STOK;

    SELECT MH, LOT, SLCAN AS SLC, SLCO AS SLTK, SLTHIEU AS SLT, STATUS FROM #STNG;
END;
