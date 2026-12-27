using System.Globalization;
using PCTP.Modules.GiaoHangKhach;
using PCTP.ClassSQL;
using PCTP.Domain.Interfaces;
using PCTP.FuctionMain;
using PCTP.Infrastructure.Repositories;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.CodeDom.Compiler;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// Implementation duy nhất của ITableOrderRepository. Toàn bộ SQL đọc/ghi
    /// Purchase_Order_* — tách nguyên khối từ region "IPhieuOrderTableRepository"
    /// cũ trong PhieuRepository. Cần IIFSRepository để SoSanhDonHangVoiIFS đối chiếu.
    ///
    /// Được <see cref="PCTP.Modules.GiaoHangKhach.TableOrderLoad.OrderTableLoadStrategy"/>
    /// và <see cref="PCTP.Modules.GiaoHangKhach.Services.PhieuService"/> tiêu thụ như một
    /// dependency RIÊNG (không đi qua IPhieuRepository) — xem WORKFLOW_GIAOHANGKHACH.md
    /// mục 3 (Order Load Strategy) để biết vì sao interface này bị tách khỏi PhieuRepository.
    /// </summary>
    public sealed class TableOrderRepo : ITableOrderRepository
    {
        private readonly PhieuSqlExecutor _db;
        private readonly IIFSRepository _ifsRepo;

        /// <summary>
        /// Uỷ quyền cho IPhieuTmpRepository.InsertTmpRow — tránh lặp lại SQL INSERT
        /// bảng TMP (STT/CUA/TRUYEN/MAHANG/TENHANG/LOT/DV/SOLUONG/NGAYGIAO/GEAR/GIOGIAO/
        /// PO_NO/TTPHIEU) đã có sẵn ở PhieuTmpRepository — 2 repo khác nhau nhưng cùng
        /// ghi vào 1 bảng TMP với cùng 1 schema, không nên tự SQL riêng ở đây nữa.
        /// </summary>
        private readonly IPhieuTmpRepository _phieuTmpRepo;
        private readonly ISiteContext _site;
        private readonly CustomerConfig _cfg;

        public TableOrderRepo(
            PhieuSqlExecutor db,
            IPhieuTmpRepository phieuTmpRepo,
            IIFSRepository ifsRepo = null,
            ISiteContext site = null,
            CustomerConfig cfg = null)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _cfg = cfg;
            _db = db ?? throw new ArgumentNullException(nameof(db));
            _phieuTmpRepo = phieuTmpRepo ?? throw new ArgumentNullException(nameof(phieuTmpRepo));
            _ifsRepo = ifsRepo ?? IFSRepository.Create();
        }

        // ============================================================
        // ITableOrderRepository
        // ============================================================

        public DataTable LoadPhieuTuBangRieng(
            string ngayGiao,
            string gioFilter,
            bool isLoaiSP,
            string dockCodeSP,
            CustomerConfig cfg,
            string tenBangOverride = null)
        {
            if (cfg == null)
                throw new ArgumentNullException(nameof(cfg));

            string tenBang =
                !string.IsNullOrWhiteSpace(tenBangOverride)
                    ? tenBangOverride
                    : cfg.Delivery.OrderTable;

            _db.ValidateTableName(tenBang);

            // --------------------------------------------------------
            // Filter giờ
            // --------------------------------------------------------

            string whereGio = BuildWhereGio(gioFilter);

            // --------------------------------------------------------
            // Filter loại sản phẩm
            // --------------------------------------------------------

            string whereSP = "";

            if (cfg.Delivery.CoLoaiSP)
            {
                string safeDockCode =
                    (dockCodeSP ?? "").Replace("'", "''");

                whereSP = isLoaiSP
                    ? $"AND RTRIM(o.CUA) = '{safeDockCode}' "
                    : $"AND RTRIM(o.CUA) <> '{safeDockCode}' ";
            }

            // --------------------------------------------------------
            // Query
            // --------------------------------------------------------

            string safeNgayGiao =
                (ngayGiao ?? "").Replace("'", "''");

            // Một record nguồn = một dòng đơn. Không GROUP BY / SUM / MAX:
            // nếu gộp theo PO + Part + phút sẽ làm biến mất dòng nguồn và khiến
            // trạng thái giao/LOT không còn ánh xạ được về đúng dòng đơn.
            // Số PO hiển thị/in của YMVN (CoGear) nằm ở PO_ITEM (đã chuyển từ CUA); CUA/TRUYEN
            // giờ là cửa (dock). Chỉ YMVN mới thêm cột này để không đổi dữ liệu TMP của khách khác (HTN).
            string poItemSelect = cfg.Delivery.CoGear
                ? "    o.Oder_no                            AS PO_ITEM, "
                : "";

            string sql =
                "SELECT " +
                "    o.Oder_no                            AS PO_NO, " +
                poItemSelect +
                "    CONVERT(VARCHAR(5), o.NgayGiao, 108) AS GIO, " +
                "    o.CUA                                AS CUA, " +
                "    o.CUA                                AS TRUYEN, " +
                "    o.Part_no                            AS MAHANG, " +
                "    o.Part_name                          AS TENHANG, " +
                "    ''                                   AS LOT, " +
                "    'PCS'                                AS DV, " +
                "    o.Slgiao                             AS SOLUONG, " +
                "    o.QCDG                               AS QCDG, " +
                "    ''                                   AS HOP, " +
                "    ISNULL(o.Gear, '')                   AS GEAR, " +
                "    'NG'                                 AS STATUS, " +
                "    'NG'                                 AS STATUSDOC, " +
                "    ''                                   AS TTPHIEU, " +
                "    ''                                   AS Note, " +
                "    o.NgayGiao                           AS NGAYGIAO, " +
                "    o.Oder_no                            AS ORDER_NO " +
                $"FROM [{tenBang}] o " +
                $"WHERE CAST(o.NgayGiao AS DATE) = '{safeNgayGiao}' " +
                whereGio +
                whereSP +
                "ORDER BY " +
                "    GIO, o.CUA, o.Part_no, o.Oder_no";

            DataTable dt = _db.LoadData(sql);

            // --------------------------------------------------------
            // STT
            // --------------------------------------------------------

            if (!dt.Columns.Contains("STT"))
                dt.Columns.Add("STT", typeof(int));

            for (int i = 0; i < dt.Rows.Count; i++)
                dt.Rows[i]["STT"] = i + 1;

            // --------------------------------------------------------
            // Merge LOT đã lưu
            // --------------------------------------------------------

            MergeLotTuBangRieng(
                dt,
                ngayGiao,
                cfg.Delivery.TenNhaMay);

            return dt;
        }

        /// <summary>
        /// Dựng điều kiện lọc giờ từ danh sách đã chọn. Chấp nhận 2 dạng:
        ///  - số nguyên "13"        : lọc theo giờ (DATEPART(HH) = 13)
        ///  - "HH:mm" / "HH:mm:ss"  : lọc đúng khung giờ (ví dụ "11:20:00" của YMVN,
        ///    lấy từ GetDanhSachGioYMVN) — khớp GioRowFilter vốn đã tách theo ':'.
        /// Giá trị được parse rồi dựng lại, không nối chuỗi người dùng vào SQL.
        /// </summary>
        private static string BuildWhereGio(string gioFilter)
        {
            if (string.Equals(gioFilter.Trim(), "__NO_SELECTED_HOURS__", StringComparison.Ordinal))
                return "AND 1 = 0 ";

            if (string.IsNullOrWhiteSpace(gioFilter))
                return "";

            var hours = new List<int>();
            var slots = new List<string>();

            foreach (string raw in gioFilter.Split(','))
            {
                string g = raw.Trim().Trim('\'');
                if (string.IsNullOrWhiteSpace(g))
                    continue;

                if (g.IndexOf(':') >= 0)
                {
                    TimeSpan ts;
                    if (!TimeSpan.TryParse(g, CultureInfo.InvariantCulture, out ts)
                        || ts < TimeSpan.Zero || ts >= TimeSpan.FromHours(24))
                        throw new ArgumentException($"Giờ giao không hợp lệ: '{g}'");

                    string slot = ts.ToString(@"hh\:mm\:ss", CultureInfo.InvariantCulture);
                    if (!slots.Contains(slot))
                        slots.Add(slot);
                    continue;
                }

                int gio;
                if (!int.TryParse(g, NumberStyles.None, CultureInfo.InvariantCulture, out gio))
                    throw new ArgumentException($"Giờ giao không hợp lệ: '{g}'");
                if (gio < 0 || gio > 23)
                    throw new ArgumentException($"Giờ giao phải nằm trong khoảng 0-23: '{g}'");
                if (!hours.Contains(gio))
                    hours.Add(gio);
            }

            var conditions = new List<string>();
            if (hours.Count > 0)
                conditions.Add($"DATEPART(HH, o.NgayGiao) IN ({string.Join(",", hours)})");
            if (slots.Count > 0)
                conditions.Add("CONVERT(VARCHAR(8), o.NgayGiao, 108) IN ("
                    + string.Join(",", slots.Select(x => "'" + x + "'")) + ")");

            return conditions.Count == 0
                ? ""
                : "AND (" + string.Join(" OR ", conditions) + ") ";
        }

        private string GetConfiguredOrderTable()
        {
            if (_cfg == null || _cfg.Delivery == null)
                throw new InvalidOperationException("TableOrderRepo chưa nhận CustomerConfig động.");
            string table = _cfg.Delivery.OrderTable;
            if (string.IsNullOrWhiteSpace(table))
                throw new InvalidOperationException("Delivery.OrderTable chưa được cấu hình cho khách hàng " + _cfg.CustomerNo + ".");
            _db.ValidateTableName(table);
            return table;
        }

        private string GetConfiguredCustomerNo()
        {
            if (_cfg == null || _cfg.Delivery == null)
                throw new InvalidOperationException("TableOrderRepo chưa nhận CustomerConfig động.");
            return string.IsNullOrWhiteSpace(_cfg.Delivery.CustomerNoIFS)
                ? _cfg.CustomerNo
                : _cfg.Delivery.CustomerNoIFS.Trim();
        }

        private string GetGearHistorySelect()
        {
            if (_cfg == null || _cfg.Delivery == null || !_cfg.Delivery.CoGear)
                return "    '' AS GEAR, ";
            string column = _cfg.Delivery.GearHistoryColumn;
            if (string.IsNullOrWhiteSpace(column) || column.Length > 128)
                throw new InvalidOperationException("Delivery.GearHistoryColumn chưa được cấu hình.");
            for (int i = 0; i < column.Length; i++)
            {
                char ch = column[i];
                if (!(ch >= 'A' && ch <= 'Z') && !(ch >= 'a' && ch <= 'z') &&
                    !(ch >= '0' && ch <= '9') && ch != '_')
                    throw new InvalidOperationException("GearHistoryColumn chỉ được chứa A-Z, a-z, 0-9 và '_'.");
            }
            return "    ISNULL([" + column + "],'') AS GEAR, ";
        }

        private string GetConfiguredSpDockCode()
        {
            if (_cfg == null || _cfg.Delivery == null || string.IsNullOrWhiteSpace(_cfg.Delivery.DockCodeSP))
                throw new InvalidOperationException("Delivery.DockCodeSP chưa được cấu hình.");
            return _cfg.Delivery.DockCodeSP.Trim();
        }

        // ============================================================
        // Load phiếu đang đọc YMVN
        // ============================================================

        public DataTable LoadPhieuDangDocYMVN(
            string tmpTable,
            bool isLoaiSP = false)
        {
            _db.ValidateTableName(tmpTable);

            if (isLoaiSP)
            {
                string sql = $@"
            SELECT
                STT,
                NGAYGIAO AS WANTED_DELIVERY_DATE,
                SLGIAO AS BUY_QTY_DUE,
                'pcs' AS DV,
                '' AS Gear,
                NHAMAY,
                PO_NO AS PO_NO,
                MAHANG AS CUSTOMER_PART_NO,
                TENHANG AS CATALOG_DESC,
                CUA AS DOCK_CODE,
                '' AS HOP,
                '' AS XE,
                LOTNO AS LOT,
                STATUS
            FROM [{tmpTable}]";

                return _db.LoadData(sql);
            }

            string sqlNormal = $@"
            SELECT
                STT,
                NGAYGIAO AS WANTED_DELIVERY_DATE,
                SOLUONG AS BUY_QTY_DUE,
                DV,
                NHAMAY,
                CUA AS PO,
                MAHANG AS CUSTOMER_PART_NO,
                TENHANG AS CATALOG_DESC,
                TRUYEN AS DOCK_CODE,
                '' AS HOP,
                '' AS XE,
                LOT,
                STATUS,
                TTPHIEU AS Gear
            FROM [{tmpTable}]";

            return _db.LoadData(sqlNormal);
        }



        // ============================================================
        // Hàng thiếu YMVN
        // ============================================================

        public DataTable LoadHangThieuYMVN(
            string ngayXuatMDY,
            bool isLoaiSP)
        {
            var dt = new DataTable();
            dt.Columns.Add("MAHANG");
            dt.Columns.Add("SLGIAO", typeof(int));
            dt.Columns.Add("SLTONKHO", typeof(int));
            dt.Columns.Add("SLTHIEU", typeof(int));
            dt.Columns.Add("NGUYENNHAN", typeof(string));

            string orderTable = GetConfiguredOrderTable();
            string dockCode = GetConfiguredSpDockCode().Replace("'", "''");
            string dockWhere = isLoaiSP ? $"AND CUA = '{dockCode}'" : $"AND CUA <> '{dockCode}'";
            string safeDate = (ngayXuatMDY ?? "").Replace("'", "''");
            string sqlGiao = "SELECT Part_no AS MAHANG, SUM(Slgiao) AS SLGIAO, MIN(NgayGiao) AS THOIGIAODAU " +
                $"FROM [{orderTable}] " +
                $"WHERE CONVERT(VARCHAR(10), NgayGiao, 101) = '{safeDate}' " +
                dockWhere + " GROUP BY Part_no";
            DataTable giao = _db.LoadData(sqlGiao);

            string site = _site.SiteCode;
            var resolver = new DeliveryStockPartResolver();
            Func<string, string> normalizeCustomerPart = value => (value ?? string.Empty).Trim()
                .Replace("-", string.Empty).Replace(" ", string.Empty).ToUpperInvariant();
            var candidatesByCustomerPart = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
            var reasonByCustomerPart = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

            foreach (string customerPart in giao.AsEnumerable()
                .Select(x => (x["MAHANG"]?.ToString() ?? string.Empty).Trim())
                .Where(x => x.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                string key = normalizeCustomerPart(customerPart);
                if (candidatesByCustomerPart.ContainsKey(key)) continue;
                string customerNo = GetConfiguredCustomerNo();
                var allCandidates = resolver.ResolveCandidates(site, customerNo, customerPart);
                var usable = allCandidates.Where(x => x.IsUsable)
                    .Select(x => x.StockPartNo).Where(x => !string.IsNullOrWhiteSpace(x))
                    .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
                candidatesByCustomerPart[key] = usable;

                var invalid = allCandidates.Where(x => !x.IsUsable).ToList();
                if (usable.Count == 0)
                    reasonByCustomerPart[key] = resolver.Resolve(site, customerNo, customerPart).Message;
                else if (invalid.Count > 0)
                    reasonByCustomerPart[key] = "Cảnh báo: một số biến thể không được tính tồn vì chưa đủ điều kiện mapping/quy đổi: " +
                        string.Join("; ", invalid.Select(x => x.StockPartNo + " [" + x.QtyConversion +
                            (x.CatalogCount > 1 ? ", CatalogNo không duy nhất" : "") + "]").Distinct(StringComparer.OrdinalIgnoreCase)) +
                        ". Cần xác nhận IFS trước khi giao.";
            }

            var allFactoryParts = candidatesByCustomerPart.Values.SelectMany(x => x)
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var fifoLots = new DeliveryStockResolverFifo().Load(site, allFactoryParts);

            foreach (DataRow r in giao.AsEnumerable()
                .OrderBy(x => x["THOIGIAODAU"] == DBNull.Value ? DateTime.MaxValue : Convert.ToDateTime(x["THOIGIAODAU"]))
                .ThenBy(x => normalizeCustomerPart(x["MAHANG"]?.ToString()), StringComparer.OrdinalIgnoreCase))
            {
                string customerPart = (r["MAHANG"]?.ToString() ?? "").Trim();
                string key = normalizeCustomerPart(customerPart);
                int orderedQty = DbValueHelper.SafeInt(r["SLGIAO"]);
                List<string> parts;
                if (!candidatesByCustomerPart.TryGetValue(key, out parts) || parts.Count == 0)
                {
                    reasonByCustomerPart.TryGetValue(key, out string noMappingReason);
                    dt.Rows.Add(customerPart, orderedQty, 0, orderedQty,
                        string.IsNullOrWhiteSpace(noMappingReason) ? "Không có Inventory Part hợp lệ để tính tồn." : noMappingReason);
                    continue;
                }

                var partSet = new HashSet<string>(parts, StringComparer.OrdinalIgnoreCase);
                int available = fifoLots.Where(x => partSet.Contains(x.PartNo)).Sum(x => Math.Max(x.AvailableQty, 0));
                int allocated = Math.Min(orderedQty, available);
                int remaining = allocated;
                foreach (var lot in fifoLots.Where(x => partSet.Contains(x.PartNo)))
                {
                    if (remaining <= 0) break;
                    int take = Math.Min(lot.AvailableQty, remaining);
                    lot.AvailableQty -= take;
                    remaining -= take;
                }

                int shortage = orderedQty - allocated;
                reasonByCustomerPart.TryGetValue(key, out string warning);
                if (shortage > 0 || !string.IsNullOrWhiteSpace(warning))
                    dt.Rows.Add(customerPart, orderedQty, allocated, shortage, warning ?? string.Empty);
            }
            return dt;
        }

        // ============================================================
        // Danh sách giờ YMVN
        // ============================================================

        public IReadOnlyList<string> GetDanhSachGioYMVN(
            string ngayXuatMDY)
        {
            string safeDate =
                (ngayXuatMDY ?? "").Replace("'", "''");

            string sql =
                "SELECT DISTINCT " +
                "    CONVERT(VARCHAR(8), NgayGiao, 108) AS TIMES " +
                $"FROM [{GetConfiguredOrderTable()}] " +
                $"WHERE CONVERT(VARCHAR(10), NgayGiao, 101) = '{safeDate}' " +
                "ORDER BY TIMES";

            DataTable dt = _db.LoadData(sql);

            return dt.Rows
                .Cast<DataRow>()
                .Select(r => r["TIMES"]?.ToString() ?? "")
                .ToList();
        }

        // ============================================================
        // Giờ giao YMVN
        // ============================================================

        public IReadOnlyList<string> GetGioGiaoYMVN(
            string ngayGiao)
        {
            string safeDate =
                (ngayGiao ?? "").Replace("'", "''");

            string sql =
                "SELECT DISTINCT " +
                "    RIGHT('0' + CAST(DATEPART(HH, NgayGiao) AS VARCHAR), 2) " +
                "    + ':' + " +
                "    RIGHT('0' + CAST(DATEPART(MI, NgayGiao) AS VARCHAR), 2) " +
                "    AS GIO " +
                $"FROM [{GetConfiguredOrderTable()}] " +
                $"WHERE CAST(NgayGiao AS DATE) = '{safeDate}' " +
                "ORDER BY GIO";

            DataTable dt = _db.LoadData(sql);

            return dt.AsEnumerable()
                .Select(r => r["GIO"]?.ToString() ?? "")
                .ToList();
        }

        // ============================================================
        // Upload MilkRun SP
        // ============================================================

        public void UploadMilkrunSP(
            DataTable donHang,
            string ngayGiao)
        {
            if (donHang == null)
                throw new ArgumentNullException(nameof(donHang));

            // Toàn bộ upload chạy trong MỘT transaction: lỗi giữa chừng → rollback hết,
            // không để lại dữ liệu dở. Kiểm tra tồn tại + INSERT gộp thành một câu lệnh
            // (UPDLOCK, HOLDLOCK) để hai lần upload song song không chèn trùng.
            using (var conn = new SqlConnection(_db.Sql.B7R2_FCCdb))
            {
                conn.Open();
                using (var tran = conn.BeginTransaction())
                {
                    try
                    {
                        UploadMilkrunSPCore(conn, tran, donHang, ngayGiao);
                        tran.Commit();
                    }
                    catch
                    {
                        try { tran.Rollback(); } catch { /* connection có thể đã đóng */ }
                        throw;
                    }
                }
            }
        }

        private void UploadMilkrunSPCore(
            SqlConnection conn,
            SqlTransaction tran,
            DataTable donHang,
            string ngayGiao)
        {
            foreach (DataRow row in donHang.Rows)
            {
                string dockCode =
                    row["DOCK_CODE"]?.ToString() ?? "";

                if (!string.Equals(dockCode.Trim(), GetConfiguredSpDockCode(), StringComparison.OrdinalIgnoreCase))
                    continue;

                string po =
                    row["PO"]?.ToString() ?? "";

                string pno =
                    row["CUSTOMER_PART_NO"]?.ToString() ?? "";

                string name =
                    row["CATALOG_DESC"]?.ToString() ?? "";

                int sl =
                    DbValueHelper.SafeInt(
                        row["BUY_QTY_DUE"]);

                _db.ExecuteNonQuery(
                    conn,
                    tran,
                    $@"IF NOT EXISTS
                (
                    SELECT 1
                    FROM [{GetConfiguredOrderTable()}] WITH (UPDLOCK, HOLDLOCK)
                    WHERE Oder_no = @po
                      AND Part_no = @pno
                      AND CONVERT(date, NgayGiao) = CONVERT(date, CONVERT(datetime, @ng))
                )
                INSERT INTO [{GetConfiguredOrderTable()}]
                (
                    Oder_no,
                    Part_no,
                    Part_name,
                    NgayGiao,
                    Slgiao,
                    QCDG,
                    CUA
                )
                VALUES
                (
                    @po,
                    @pno,
                    @name,
                    @ng,
                    @sl,
                    0,
                    @dock
                )",
                    new SqlParameter("@po", po),
                    new SqlParameter("@pno", pno),
                    new SqlParameter("@name", name),
                    new SqlParameter("@ng", ngayGiao),
                    new SqlParameter("@sl", sl),
                    new SqlParameter("@dock", GetConfiguredSpDockCode()));
            }
        }

        // ============================================================
        // Insert TMP YMVN
        // ============================================================

        public void InsertTmpYMVN(
            string stt,
            string cua,
            string truyen,
            string maHang,
            string tenHang,
            string lot,
            string dv,
            int slXuat,
            string ngayGiao,
            string gear,
            string gioXuat,
            string tmpTable,
            string poNo = "",
            string cusPoNo = "",
            string poItem = "")
        {
            // Uỷ quyền cho IPhieuTmpRepository — cùng schema bảng TMP, không tự viết
            // lại SQL INSERT ở đây nữa (xem ghi chú tại field _phieuTmpRepo).
            _phieuTmpRepo.InsertTmpRow(
                tmpTable,
                stt, cua, truyen, maHang, tenHang,
                lot, dv, slXuat, ngayGiao, gear,
                gioXuat, poNo, cusPoNo, poItem);
        }

        // ============================================================
        // So sánh đơn hàng bảng riêng với IFS
        // ============================================================

        public DataTable SoSanhDonHangVoiIFS(
     DataTable donHangBangRieng, DataTable ifsDataDaLoc,
     CustomerConfig cfg)
        {
            if (donHangBangRieng == null)
                throw new ArgumentNullException(nameof(donHangBangRieng));

            if (cfg == null)
                throw new ArgumentNullException(nameof(cfg));

            var result = new DataTable();
            result.Columns.Add("MAHANG", typeof(string));
            result.Columns.Add("SL_BANG_RIENG", typeof(int));
            result.Columns.Add("SL_IFS", typeof(int));
            result.Columns.Add("CHENH_LECH", typeof(int));
            result.Columns.Add("GHI_CHU", typeof(string));

            string customerNoIFS =
                !string.IsNullOrEmpty(cfg.Delivery.CustomerNoIFS)
                    ? cfg.Delivery.CustomerNoIFS
                    : cfg.CustomerNo;

            if (string.IsNullOrEmpty(customerNoIFS))
                return result;

            // ✅ Dùng thẳng dữ liệu ĐÃ LỌC (giờ + SP/MP) truyền từ ngoài vào —
            // KHÔNG tự query Oracle nữa, tránh trùng lặp + mất 2 lớp lọc đã có
            // ở PhieuService (FilterIfsDataByGio / _rowCategoryFilter.Filter).
            DataTable ifsData = ifsDataDaLoc ?? new DataTable();

            // --------------------------------------------------------
            // Tổng số lượng bảng riêng
            // --------------------------------------------------------
            var slBangRieng =
                donHangBangRieng
                    .AsEnumerable()
                    .GroupBy(r => r["MAHANG"]?.ToString()?.Trim() ?? "")
                    .Where(g => !string.IsNullOrEmpty(g.Key))
                    .ToDictionary(
                        g => g.Key,
                        g => g.Sum(r => DbValueHelper.SafeInt(r["SOLUONG"])),
                        StringComparer.OrdinalIgnoreCase);

            // --------------------------------------------------------
            // Tổng số lượng IFS (đã lọc từ ngoài)
            // --------------------------------------------------------
            var slIfs =
                ifsData
                    .AsEnumerable()
                    .GroupBy(r => r["MAHANG"]?.ToString()?.Trim() ?? "")
                    .Where(g => !string.IsNullOrEmpty(g.Key))
                    .ToDictionary(
                        g => g.Key,
                        g => g.Sum(r => DbValueHelper.SafeInt(r["SOLUONG"])),
                        StringComparer.OrdinalIgnoreCase);

            // --------------------------------------------------------
            // Merge danh sách mã
            // --------------------------------------------------------
            var tatCaMaHang = slBangRieng.Keys.Union(slIfs.Keys, StringComparer.OrdinalIgnoreCase);

            foreach (string ma in tatCaMaHang)
            {
                int slBR = slBangRieng.TryGetValue(ma, out int a) ? a : 0;
                int slIF = slIfs.TryGetValue(ma, out int b) ? b : 0;
                int chenh = slBR - slIF;

                string ghiChu = "";
                if (slBR > 0 && slIF == 0)
                    ghiChu = "THIẾU_IFS — không thấy PO trên IFS";
                else if (slBR == 0 && slIF > 0)
                    ghiChu = "THIẾU_BANG_RIENG — IFS có đơn nhưng chưa nhập bảng riêng";
                else if (chenh != 0)
                    ghiChu = $"CHÊNH SỐ LƯỢNG: {chenh:+0;-0}";

                if (!string.IsNullOrEmpty(ghiChu))
                    result.Rows.Add(ma, slBR, slIF, chenh, ghiChu);
            }

            return result;
        }

        // ============================================================
        // Private: Merge LOT từ LUUPHIEUGIAOHANG
        // ============================================================

        private void MergeLotTuBangRieng(
     DataTable dt,
     string ngayGiao,
     string tenNhaMay)
        {
            if (dt == null || dt.Rows.Count == 0)
                return;

            if (string.IsNullOrWhiteSpace(tenNhaMay))
                return;

            string safeNgay =
                (ngayGiao ?? "").Replace("'", "''");

            string safeNhaMay =
                tenNhaMay.Replace("'", "''");

            // Note chỉ có ở một số DB/khách hàng: chỉ SELECT khi cột tồn tại.
            object coNote = _db.ExecuteScalar(
                "SELECT CASE WHEN COL_LENGTH('dbo.FVN_LUUPHIEUGIAOHANG', 'Note') IS NOT NULL THEN 1 ELSE 0 END");
            string noteSelect =
                Convert.ToInt32(coNote) == 1
                    ? "    ISNULL(Note,'') AS Note, "
                    : "";

            string sql =
                "SELECT " +
                "    MAHANG, " +
                "    GIOGIAO, " +
                "    LOT, " +
                "    STATUS, " +
                "    STATUSDOC, " +
                noteSelect +
                "    ISNULL(PO_NO,'') AS PO_NO, " +
                "    ISNULL(SOLUONG,0) AS SOLUONG, " +
                GetGearHistorySelect() +
                "FROM dbo.FVN_LUUPHIEUGIAOHANG " +
                $"WHERE CAST(NGAYGIAO AS DATE) = '{safeNgay}' " +
                $"AND NHAMAY = '{safeNhaMay}'";

            DataTable luuDt =
                _db.LoadData(sql);

            if (luuDt.Rows.Count == 0)
                return;

            OrderLotMerger.Merge(dt, luuDt);
        }
        public Dictionary<string, int> GetQcDongGoiBatch(
         List<string> maHangList, string customerCode)
        {
            var result = new Dictionary<string, int>(
                StringComparer.OrdinalIgnoreCase);

            if (maHangList == null || maHangList.Count == 0)
                return result;

            if (string.IsNullOrWhiteSpace(customerCode))
                throw new ArgumentException("CustomerCode là bắt buộc khi tra quy cách đóng gói.", nameof(customerCode));

            var maHangs = maHangList
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

            if (maHangs.Count == 0)
                return result;

            var parameters = new List<SqlParameter>();

            var placeholders = new List<string>();

            for (int i = 0; i < maHangs.Count; i++)
            {
                string parameterName = "@MAHANG" + i;

                placeholders.Add(parameterName);

                parameters.Add(
                    new SqlParameter(
                        parameterName,
                        SqlDbType.NVarChar,
                        100)
                    {
                        Value = maHangs[i]
                    });
            }

            parameters.Add(new SqlParameter("@CustomerCode", customerCode.Trim()));

            string sql = $@"
                    SELECT
                        ItemCode AS MAHANG,
                        Quantity AS QCDG
                    FROM dbo.B20ItemQuyCach
                    WHERE CustomerCode = @CustomerCode
                      AND IsActive = 1
                      AND IsGroup = 0
                      AND ItemCode IN ({string.Join(",", placeholders)})
                ";

            DataTable dt = _db.LoadData(
                sql,
                parameters.ToArray());

            foreach (DataRow row in dt.Rows)
            {
                string maHang =
                    row["MAHANG"]?.ToString()?.Trim();

                if (string.IsNullOrWhiteSpace(maHang))
                    continue;

                int qc = DbValueHelper.SafeInt(
                    row["QCDG"]);

                result[maHang] = qc;
            }

            return result;
        }
        

      
    }
}