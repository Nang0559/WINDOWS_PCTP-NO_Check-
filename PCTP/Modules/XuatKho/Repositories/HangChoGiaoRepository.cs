using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Modules.XuatKho.Models;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Shared.Common;
using PCTP.Shared.Enums;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.XuatKho.Repositories
{
    public sealed class HangChoGiaoRepository : SqlRepositoryBase, IHangChoGiaoRepository
    {
        private readonly ISiteContext _site;

        public HangChoGiaoRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null) : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        protected override string AmbientSiteCode => _site.SiteCode;

        // ============================================================
        // INSERT
        // ============================================================
        public int Insert(HangChoGiao item)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("Insert HangChoGiao phải chạy trong transaction.");

            if (item == null)
                throw new ArgumentNullException(nameof(item));

            if (string.IsNullOrWhiteSpace(item.MaHang))
                throw new ArgumentException("MaHang không được để trống.", nameof(item));

            if (item.SoLuong <= 0)
                throw new ArgumentOutOfRangeException(nameof(item.SoLuong), "Số lượng phải lớn hơn 0.");

            // ── Đổ đúng 1 trong 3 cột FK theo ReferenceType — 2 cột còn lại NULL ────
            int? phieuKhachTraId = null;
            int? phieuXuLyBatThuongId = null;
            string dinhDanhPhieuGiao = null;

            switch (item.ReferenceType)
            {
                case StockExportReferenceType.PhieuKhachTra:
                    phieuKhachTraId = item.ReferenceId;
                    break;

                case StockExportReferenceType.PhieuXuLyBatThuong:
                    phieuXuLyBatThuongId = item.ReferenceId;
                    break;

                case StockExportReferenceType.PhieuGiao:
                case StockExportReferenceType.ChoGiaoBu:
                    // Cả PhieuGiao và ChoGiaoBu đều dùng chung cột DinhDanhPhieuGiao,
                    // phân biệt bằng prefix do StockExportReferenceFormatter sinh ra
                    // ("PGH#..." / "CGB#..."), và được parse ngược lại trong Map().
                    dinhDanhPhieuGiao = StockExportReferenceFormatter.Format(item.ReferenceType, item.ReferenceId);
                    break;

                case null:
                    break;
            }

            object id = ExecuteScalar(
                @"INSERT INTO FVN_HangChoGiao
                (SiteCode, MaHang, PartNo, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                 PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                 TrangThai, NgayXuatKho, NguoiXuatKho, Note, MaterialLotId)
              OUTPUT INSERTED.Id
              VALUES
                (@site, @maHang, @maHang, @lotThung, @lotGoc, @sl, @slotId, @loai,
                 @pkt, @pxl,
                 CASE WHEN @pkt IS NOT NULL THEN
                     (SELECT CASE WHEN COUNT_BIG(*)=1 THEN MIN(ct.Id) END
                      FROM dbo.FVN_PhieuTraHangCT ct
                      WHERE ct.SiteCode=@site AND ct.PhieuTraHangId=@pkt AND ct.PartNo=@maHang)
                     ELSE NULL END,
                 @ddpg,
                 @trangThai, GETDATE(), @nguoiXuat, @note,
                 dbo.ufn_FVN_ResolveMaterialLotId(@site, @maHang, @lotGoc, 1))",
                new SqlParameter("@maHang", item.MaHang),
                new SqlParameter("@lotThung", (object)item.LotThung ?? DBNull.Value),
                new SqlParameter("@lotGoc", (object)item.LotGoc ?? DBNull.Value),
                new SqlParameter("@sl", item.SoLuong),
                new SqlParameter("@slotId", (object)item.SlotIdNguon ?? DBNull.Value),
                new SqlParameter("@loai", item.LoaiYeuCauGiao.ToString()),
                new SqlParameter("@pkt", (object)phieuKhachTraId ?? DBNull.Value),
                new SqlParameter("@pxl", (object)phieuXuLyBatThuongId ?? DBNull.Value),
                new SqlParameter("@ddpg", (object)dinhDanhPhieuGiao ?? DBNull.Value),
                new SqlParameter("@trangThai", HangChoGiaoStatus.ChoGiao.ToString()),
                new SqlParameter("@nguoiXuat", (object)item.NguoiXuatKho ?? DBNull.Value),
                new SqlParameter("@note", (object)item.Note ?? DBNull.Value));

            return Convert.ToInt32(id);
        }

        public void InsertPickDetails(int hangChoGiaoId, int slotId, IList<StockSlotLot> lots)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("InsertPickDetails phải chạy trong transaction.");
            if (hangChoGiaoId <= 0 || slotId <= 0)
                throw new ArgumentOutOfRangeException("ID phiếu chờ giao hoặc Slot không hợp lệ.");
            if (lots == null || lots.Count == 0)
                throw new InvalidOperationException("Không có chi tiết LOT để lưu cho phép huỷ chờ giao.");

            int total = 0;
            foreach (var lot in lots)
            {
                if (lot == null || lot.Quantity <= 0 || string.IsNullOrWhiteSpace(lot.LotNo) ||
                    string.IsNullOrWhiteSpace(lot.ItemCode))
                    throw new InvalidOperationException("Chi tiết pick có LOT/mã hàng/số lượng không hợp lệ.");

                ExecuteNonQuery(
                    @"INSERT INTO FVN_HangChoGiaoPickDetail
                      (SiteCode, HangChoGiaoId, SlotIdNguon, ItemCode, PartNo, LotNo, Quantity, TemCode, QrData, ImportDate, PhieuStatus, MaterialLotId)
                      VALUES (@site, @id, @slot, @item, @item, @lot, @qty, @tem, @qr, @date, @status,
                              dbo.ufn_FVN_ResolveMaterialLotId(@site, @item, @lot, 1))",
                    new SqlParameter("@id", hangChoGiaoId),
                    new SqlParameter("@slot", slotId),
                    new SqlParameter("@item", lot.ItemCode),
                    new SqlParameter("@lot", lot.LotNo),
                    new SqlParameter("@qty", lot.Quantity),
                    new SqlParameter("@tem", (object)lot.TemCode ?? DBNull.Value),
                    new SqlParameter("@qr", (object)lot.RawQr ?? DBNull.Value),
                    new SqlParameter("@date", (object)lot.ImportDate ?? DBNull.Value),
                    new SqlParameter("@status", lot.PhieuStatus));
                total += lot.Quantity;
            }

            if (total <= 0)
                throw new InvalidOperationException("Tổng chi tiết pick phải lớn hơn 0.");
        }

        public IList<StockSlotLot> GetPickDetails(int hangChoGiaoId)
        {
            DataTable dt = LoadData(
                @"SELECT ItemCode, LotNo, Quantity, TemCode, QrData, ImportDate, PhieuStatus
                  FROM FVN_HangChoGiaoPickDetail
                  WHERE SiteCode = @site AND HangChoGiaoId = @id
                  ORDER BY Id",
                new SqlParameter("@id", hangChoGiaoId));

            return dt.Rows.Cast<DataRow>().Select(r => new StockSlotLot
            {
                ItemCode = Convert.ToString(r["ItemCode"]),
                LotNo = Convert.ToString(r["LotNo"]),
                Quantity = Convert.ToInt32(r["Quantity"]),
                TemCode = r["TemCode"] == DBNull.Value ? null : Convert.ToString(r["TemCode"]),
                RawQr = r["QrData"] == DBNull.Value ? null : Convert.ToString(r["QrData"]),
                ImportDate = r["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(r["ImportDate"]),
                PhieuStatus = r["PhieuStatus"] == DBNull.Value ? (byte)0 : Convert.ToByte(r["PhieuStatus"])
            }).ToList();
        }

        public int CountPending()
        {
            object value = ExecuteScalar(
                "SELECT COUNT(*) FROM FVN_HangChoGiao WHERE SiteCode = @site AND TrangThai = @status",
                new SqlParameter("@status", HangChoGiaoStatus.ChoGiao.ToString()));
            return value == null || value == DBNull.Value ? 0 : Convert.ToInt32(value);
        }

        public List<HangChoGiao> GetPending()
        {
            DataTable dt = LoadData(
                @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                         PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                         TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
                  FROM FVN_HangChoGiao
                  WHERE SiteCode = @site AND TrangThai = @status
                  ORDER BY NgayXuatKho, Id",
                new SqlParameter("@status", HangChoGiaoStatus.ChoGiao.ToString()));
            return dt.Rows.Cast<DataRow>().Select(Map).ToList();
        }

        // ============================================================
        // ĐỌC — KHÓA DÒNG (bắt buộc trong transaction)
        // ============================================================
        public HangChoGiao GetForUpdate(int id)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("GetForUpdate phải chạy trong transaction.");

            DataTable dt = LoadData(
                @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                     PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                     TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
              FROM FVN_HangChoGiao WITH (UPDLOCK, ROWLOCK)
              WHERE SiteCode = @site AND Id = @id",
                new SqlParameter("@id", id));

            return dt.Rows.Count == 0 ? null : Map(dt.Rows[0]);
        }

        // ============================================================
        // ĐỌC — KHÔNG KHÓA (tra cứu/hiển thị UI)
        // ============================================================
        public HangChoGiao GetById(int id)
        {
            DataTable dt = LoadData(
                @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                     PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                     TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
              FROM FVN_HangChoGiao
              WHERE SiteCode = @site AND Id = @id",
                new SqlParameter("@id", id));

            return dt.Rows.Count == 0 ? null : Map(dt.Rows[0]);
        }

        // ============================================================
        // CẬP NHẬT TRẠNG THÁI
        // ============================================================
        public void UpdateStatus(int id, HangChoGiaoStatus status, string nguoiGiao = null)
        {
            // Chỉ ghi NgayGiao/NguoiGiao khi status chuyển thành DaGiao — các trạng thái
            // khác (DangGiao, Huy) giữ nguyên 2 cột này (CASE WHEN giữ giá trị cũ).
            ExecuteNonQuery(
                @"UPDATE FVN_HangChoGiao
              SET TrangThai = @trangThai,
                  NgayGiao  = CASE WHEN @trangThai = @daGiaoStr THEN GETDATE()   ELSE NgayGiao  END,
                  NguoiGiao = CASE WHEN @trangThai = @daGiaoStr THEN @nguoiGiao  ELSE NguoiGiao END
              WHERE SiteCode = @site AND Id = @id",
                new SqlParameter("@trangThai", status.ToString()),
                new SqlParameter("@daGiaoStr", HangChoGiaoStatus.DaGiao.ToString()),
                new SqlParameter("@nguoiGiao", (object)nguoiGiao ?? DBNull.Value),
                new SqlParameter("@id", id));
        }

        // ============================================================
        // TÌM THEO CHỨNG TỪ THAM CHIẾU
        // ============================================================
        public List<HangChoGiao> GetByReference(
            StockExportReferenceType type,
            int referenceId,
            HangChoGiaoStatus? status = null)
        {
            string sql;
            var parameters = new List<SqlParameter>();

            switch (type)
            {
                case StockExportReferenceType.PhieuKhachTra:
                    sql = @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                               PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                               TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
                        FROM FVN_HangChoGiao WHERE SiteCode = @site AND PhieuKhachTraId = @refId";
                    parameters.Add(new SqlParameter("@refId", referenceId));
                    break;

                case StockExportReferenceType.PhieuXuLyBatThuong:
                    sql = @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                               PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                               TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
                        FROM FVN_HangChoGiao WHERE SiteCode = @site AND PhieuXuLyBatThuongId = @refId";
                    parameters.Add(new SqlParameter("@refId", referenceId));
                    break;

                case StockExportReferenceType.PhieuGiao:
                case StockExportReferenceType.ChoGiaoBu:
                    sql = @"SELECT Id, MaHang, LotThung, LotGoc, SoLuong, SlotIdNguon, LoaiYeuCauGiao,
                               PhieuKhachTraId, PhieuXuLyBatThuongId, PhieuTraHangCTId, DinhDanhPhieuGiao,
                               TrangThai, NgayXuatKho, NguoiXuatKho, NgayGiao, NguoiGiao, Note
                        FROM FVN_HangChoGiao WHERE SiteCode = @site AND DinhDanhPhieuGiao = @ddpg";
                    parameters.Add(new SqlParameter("@ddpg", StockExportReferenceFormatter.Format(type, referenceId)));
                    break;

                default:
                    throw new ArgumentOutOfRangeException(nameof(type), $"Không hỗ trợ ReferenceType '{type}'.");
            }

            if (status.HasValue)
            {
                sql += " AND TrangThai = @trangThai";
                parameters.Add(new SqlParameter("@trangThai", status.Value.ToString()));
            }

            sql += " ORDER BY NgayXuatKho";

            DataTable dt = LoadData(sql, parameters.ToArray());
            return dt.Rows.Cast<DataRow>().Select(Map).ToList();
        }

        // ============================================================
        // MAPPING
        // ============================================================
        private static HangChoGiao Map(DataRow r)
        {
            var (refType, refId) = ParseReference(r);

            return new HangChoGiao
            {
                Id = Convert.ToInt32(r["Id"]),
                MaHang = r["MaHang"] as string,
                LotThung = r["LotThung"] as string,
                LotGoc = r["LotGoc"] as string,
                SoLuong = Convert.ToInt32(r["SoLuong"]),
                SlotIdNguon = r["SlotIdNguon"] == DBNull.Value ? (int?)null : Convert.ToInt32(r["SlotIdNguon"]),

                LoaiYeuCauGiao = (HangChoGiaoLoai)Enum.Parse(
                    typeof(HangChoGiaoLoai), r["LoaiYeuCauGiao"].ToString()),

                TrangThai = (HangChoGiaoStatus)Enum.Parse(
                    typeof(HangChoGiaoStatus), r["TrangThai"].ToString()),

                PhieuTraHangCTId = r["PhieuTraHangCTId"] == DBNull.Value ? (int?)null : Convert.ToInt32(r["PhieuTraHangCTId"]),
                ReferenceType = refType,
                ReferenceId = refId,

                NgayXuatKho = r["NgayXuatKho"] == DBNull.Value
                    ? default : Convert.ToDateTime(r["NgayXuatKho"]),

                NguoiXuatKho = r["NguoiXuatKho"] as string,

                NgayGiao = r["NgayGiao"] == DBNull.Value
                    ? (DateTime?)null : Convert.ToDateTime(r["NgayGiao"]),

                NguoiGiao = r["NguoiGiao"] as string,
                Note = r["Note"] as string
            };
        }

        /// <summary>
        /// Đọc ngược ReferenceType/ReferenceId từ 3 cột FK vật lý.
        /// Ưu tiên PhieuKhachTraId, rồi PhieuXuLyBatThuongId, cuối cùng parse
        /// DinhDanhPhieuGiao theo prefix "PGH#"/"CGB#" do StockExportReferenceFormatter sinh ra.
        /// </summary>
        private static (StockExportReferenceType? Type, int? Id) ParseReference(DataRow r)
        {
            if (r["PhieuKhachTraId"] != DBNull.Value)
                return (StockExportReferenceType.PhieuKhachTra, Convert.ToInt32(r["PhieuKhachTraId"]));

            if (r["PhieuXuLyBatThuongId"] != DBNull.Value)
                return (StockExportReferenceType.PhieuXuLyBatThuong, Convert.ToInt32(r["PhieuXuLyBatThuongId"]));

            if (r["DinhDanhPhieuGiao"] != DBNull.Value)
            {
                string raw = r["DinhDanhPhieuGiao"].ToString();
                int hashIdx = raw.IndexOf('#');

                if (hashIdx > 0 && int.TryParse(raw.Substring(hashIdx + 1), out int parsedId))
                {
                    string prefix = raw.Substring(0, hashIdx);
                    if (prefix == "PGH") return (StockExportReferenceType.PhieuGiao, parsedId);
                    if (prefix == "CGB") return (StockExportReferenceType.ChoGiaoBu, parsedId);
                }
            }

            return (null, null);
        }

        // ============================================================
        // ĐÓNG CHỜ GIAO THEO LOT (dùng transaction ngoài, VD: CapNhapKho)
        // ============================================================
        public List<HangChoGiao> CloseChoGiaoTheoLotAndReturn(
            SqlConnection conn,
            SqlTransaction tran,
            List<string> lots,
            string nguoiGiao = null)
        {
            if (conn == null)
                throw new ArgumentNullException(nameof(conn));
            if (tran == null)
                throw new ArgumentNullException(nameof(tran));

            var result = new List<HangChoGiao>();

            var distinctLots = (lots ?? new List<string>())
                .Where(l => !string.IsNullOrWhiteSpace(l))
                .Select(l => l.Trim())
                .Distinct()
                .ToList();

            if (distinctLots.Count == 0)
                return result;

            // So khớp LOT BẮT BUỘC qua LotCodeHelper.BuildLotMatchSql (tương thích LOT
            // cũ 13 ký tự / mới 20 ký tự) — không so sánh trực tiếp bằng '=' hay IN (...).
            var matchFragments = new List<string>();
            var lotParams = new List<SqlParameter>();

            for (int i = 0; i < distinctLots.Count; i++)
            {
                string paramName = $"@lot{i}";
                matchFragments.Add(PCTP.Common.LotCodeHelper.BuildLotMatchSql("LotGoc", paramName));
                lotParams.Add(new SqlParameter(paramName, distinctLots[i]));
            }

            string sql =
                "UPDATE FVN_HangChoGiao " +
                "SET TrangThai = @trangThaiDaGiao, " +
                "    NgayGiao  = GETDATE(), " +
                "    NguoiGiao = @nguoiGiao " +
                "OUTPUT INSERTED.Id, INSERTED.MaHang, INSERTED.LotThung, INSERTED.LotGoc, " +
                "       INSERTED.SoLuong, INSERTED.SlotIdNguon, INSERTED.LoaiYeuCauGiao, " +
                "       INSERTED.PhieuKhachTraId, INSERTED.PhieuXuLyBatThuongId, INSERTED.PhieuTraHangCTId, INSERTED.DinhDanhPhieuGiao, " +
                "       INSERTED.TrangThai, INSERTED.NgayXuatKho, INSERTED.NguoiXuatKho, " +
                "       INSERTED.NgayGiao, INSERTED.NguoiGiao, INSERTED.Note " +
                "WHERE SiteCode = @site AND TrangThai = @trangThaiChoGiao " +
                $"  AND ({string.Join(" OR ", matchFragments)})";

            using (var cmd = new SqlCommand(sql, conn, tran))
            {
                cmd.Parameters.Add(new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode });
                cmd.Parameters.Add(new SqlParameter("@trangThaiChoGiao", HangChoGiaoStatus.ChoGiao.ToString()));
                cmd.Parameters.Add(new SqlParameter("@trangThaiDaGiao", HangChoGiaoStatus.DaGiao.ToString()));
                cmd.Parameters.Add(new SqlParameter("@nguoiGiao", (object)nguoiGiao ?? DBNull.Value));
                cmd.Parameters.AddRange(lotParams.ToArray());

                using (var adapter = new SqlDataAdapter(cmd))
                {
                    var table = new DataTable();
                    adapter.Fill(table);

                    foreach (DataRow row in table.Rows)
                        result.Add(Map(row));
                }
            }

            return result;
        }

        // ============================================================
        // MAPPING
        // ============================================================
        //private static HangChoGiao Map(DataRow r)
        //{
        //    var (refType, refId) = ParseReference(r);

        //    return new HangChoGiao
        //    {
        //        Id = Convert.ToInt32(r["Id"]),
        //        MaHang = r["MaHang"] as string,
        //        LotThung = r["LotThung"] as string,
        //        LotGoc = r["LotGoc"] as string,
        //        SoLuong = Convert.ToInt32(r["SoLuong"]),
        //        SlotIdNguon = r["SlotIdNguon"] == DBNull.Value ? (int?)null : Convert.ToInt32(r["SlotIdNguon"]),

        //        LoaiYeuCauGiao = (HangChoGiaoLoai)Enum.Parse(
        //            typeof(HangChoGiaoLoai), r["LoaiYeuCauGiao"].ToString()),

        //        TrangThai = (HangChoGiaoStatus)Enum.Parse(
        //            typeof(HangChoGiaoStatus), r["TrangThai"].ToString()),

        //        ReferenceType = refType,
        //        ReferenceId = refId,

        //        NgayXuatKho = r["NgayXuatKho"] == DBNull.Value
        //            ? default : Convert.ToDateTime(r["NgayXuatKho"]),

        //        NguoiXuatKho = r["NguoiXuatKho"] as string,

        //        NgayGiao = r["NgayGiao"] == DBNull.Value
        //            ? (DateTime?)null : Convert.ToDateTime(r["NgayGiao"]),

        //        NguoiGiao = r["NguoiGiao"] as string,
        //        Note = r["Note"] as string
        //    };
        //}

        /// <summary>
        /// Đọc ngược ReferenceType/ReferenceId từ 3 cột FK vật lý.
        /// Ưu tiên PhieuKhachTraId, rồi PhieuXuLyBatThuongId, cuối cùng parse
        /// DinhDanhPhieuGiao theo prefix "PGH#"/"CGB#" do StockExportReferenceFormatter sinh ra.
        /// </summary>
        //private static (StockExportReferenceType? Type, int? Id) ParseReference(DataRow r)
        //{
        //    if (r["PhieuKhachTraId"] != DBNull.Value)
        //        return (StockExportReferenceType.PhieuKhachTra, Convert.ToInt32(r["PhieuKhachTraId"]));

        //    if (r["PhieuXuLyBatThuongId"] != DBNull.Value)
        //        return (StockExportReferenceType.PhieuXuLyBatThuong, Convert.ToInt32(r["PhieuXuLyBatThuongId"]));

        //    if (r["DinhDanhPhieuGiao"] != DBNull.Value)
        //    {
        //        string raw = r["DinhDanhPhieuGiao"].ToString();
        //        int hashIdx = raw.IndexOf('#');

        //        if (hashIdx > 0 && int.TryParse(raw.Substring(hashIdx + 1), out int parsedId))
        //        {
        //            string prefix = raw.Substring(0, hashIdx);
        //            if (prefix == "PGH") return (StockExportReferenceType.PhieuGiao, parsedId);
        //            if (prefix == "CGB") return (StockExportReferenceType.ChoGiaoBu, parsedId);
        //        }
        //    }

        //    return (null, null);
        //}
    }
}

