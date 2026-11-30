using PCTP.ClassSQL;
using PCTP.Common;
using PCTP.Domain.Entities;
using PCTP.Domain.Interfaces;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Infrastructure.Repositories
{
    /// <summary>
    /// Toàn bộ thao tác DB cho bảng DOCQRCODE.
    /// </summary>

    public class DocQRRepository : IDocQRRepository
    {
        private readonly SQLPROVIDER _sql;
        private readonly CustomerConfig _cfg;  // ← thêm

        public DocQRRepository(SQLPROVIDER sql, CustomerConfig cfg)
        {
            _sql = sql;
            _cfg = cfg;
        }

        private static string Q(string table) => "[dbo].[" + table + "]";

        private string GetDocQRTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.DocQRTableSP)
                ? _cfg.Delivery.DocQRTableSP
                : _cfg.Delivery.DocQRTable;

        private string GetIfsTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.IfsTableSP)
                ? _cfg.Delivery.IfsTableSP
                : _cfg.Delivery.IfsTable;

        private string GetTmpTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.TmpTableSP)
                ? _cfg.Delivery.TmpTableSP
                : _cfg.Delivery.TmpTable;
        // ════════════════════════════════════════════════════════════════════
        // Overload không tham số — dùng config mặc định (isSP = false)
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll() => GetAll(GetDocQRTable());
        public DataTable GetAllAsTable() => GetAllAsTable(GetDocQRTable());
        public int Count() => Count(GetDocQRTable());
        public int GetMaxStt() => GetMaxStt(GetDocQRTable());
        public int CountChuaDG() => CountChuaDG(GetDocQRTable());
        public void InsertFCC(DocQRCode item) => InsertFCC(item, GetDocQRTable(), _cfg.Delivery.CoGear);
        public void UpdateHVN(DocQRCode item) => UpdateHVN(item, GetDocQRTable());
        public void UpdateSlHvn(int stt, int slMoi) => UpdateSlHvn(stt, slMoi, GetDocQRTable());
        public void Delete(int stt) => Delete(stt, GetDocQRTable());
        public void DeleteAll() => DeleteAll(GetDocQRTable());
        public int GetTongSlDaBan(string ma) => GetTongSlDaBan(ma, GetDocQRTable());
        public int GetSoLuongGiaoTheoMa(string ma) => GetSoLuongGiaoTheoMa(ma, GetIfsTable());
        // ════════════════════════════════════════════════════════════════════
        // Overload bool isSP — DocQRService gọi khi biết loại
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll(bool isSP) => GetAll(GetDocQRTable(isSP));
        public DataTable GetAllAsTable(bool isSP) => GetAllAsTable(GetDocQRTable(isSP));
        public int Count(bool isSP) => Count(GetDocQRTable(isSP));
        public int GetMaxStt(bool isSP) => GetMaxStt(GetDocQRTable(isSP));
        public int CountChuaDG(bool isSP) => CountChuaDG(GetDocQRTable(isSP));
        public void InsertFCC(DocQRCode item, bool isSP) => InsertFCC(item, GetDocQRTable(isSP), _cfg.Delivery.CoGear);
        public void UpdateHVN(DocQRCode item, bool isSP) => UpdateHVN(item, GetDocQRTable(isSP));
        public void UpdateSlHvn(int stt, int slMoi, bool isSP) => UpdateSlHvn(stt, slMoi, GetDocQRTable(isSP));
        public void Delete(int stt, bool isSP) => Delete(stt, GetDocQRTable(isSP));
        public void DeleteAll(bool isSP) => DeleteAll(GetDocQRTable(isSP));
        public int GetTongSlDaBan(string ma, bool isSP) => GetTongSlDaBan(ma, GetDocQRTable(isSP));
        public int GetSoLuongGiaoTheoMa(string ma, bool isSP) => GetSoLuongGiaoTheoMa(ma, GetIfsTable(isSP));

        // ════════════════════════════════════════════════════════════════════
        // Implementations — giữ nguyên, chỉ nhận tên bảng động
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll(string docQrTable)
        {
            string query =
                $"SELECT STT, LOTFCC, MAHANGFCC, MAFCC, SLTEMFCC, " +
                $"       LOTHVN, MAHANGHVN, SLTEMHVN, GIO, KETQUA " +
                $"FROM {Q(docQrTable)} ORDER BY STT";
            DataTable dt = _sql.LoadData1(_sql.B7R2_FCCdb, query);
            var list = new List<DocQRCode>(dt.Rows.Count);
            foreach (DataRow r in dt.Rows)
                list.Add(MapRow(r));
            return list;
        }

        public int GetMaxStt(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(MAX(STT), 0) FROM {Q(docQrTable)}");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public DataTable GetAllAsTable(string docQrTable)
        {
            string query =
                $"SELECT STT, LOTFCC, MAHANGFCC, SLTEMFCC, " +
                $"       LOTHVN, MAHANGHVN, SLTEMHVN, GIO, SUALOTHVN, KETQUA " +
                $"FROM {Q(docQrTable)} ORDER BY STT";
            return _sql.LoadData1(_sql.B7R2_FCCdb, query);
        }

        public int Count(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)}");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public int CountChuaDG(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)} " +
                $"WHERE ISNULL(KETQUA,'') <> 'DG'");
            return int.TryParse(raw, out int v) ? v : 0;
        }
        //YMVN
        public string GetGearName(int gearCode)
        {
            // Tra B20Gear — Code 0 là dòng hợp lệ có Name rỗng (phiếu không phân loại Gear).
            // Không chặn gearCode <= 0 trước khi query vì sẽ loại nhầm Code 0.
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(Name,'') FROM B20Gear WHERE Code = {gearCode}");
            return raw.Trim();
        }

        public string GetGearName(string gear)
        {
            // Gear đã là chuỗi — trả thẳng, không tra DB
            // Dùng cho Purchase_Order_YMVN.Gear = "Gear C :150pcs"
            return gear?.Trim() ?? "";
        }
        public bool KiemTraDuSlGear(string maHang, string gio,
    string gear, int slCan, string docQRTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SUM(SLTEMFCC),0) " +
                $"FROM [{docQRTable}] " +
                $"WHERE MAHANGFCC = '{Esc(maHang)}' " +
                $"  AND GIO       = '{Esc(gio)}' " +
                $"  AND Gear      = '{Esc(gear)}'");

            return int.TryParse(raw, out int sl) && sl >= slCan;
        }

        public void UpdateGear(int stt, string gear, string docQRTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"UPDATE [{docQRTable}] " +
                $"SET Gear = '{Esc(gear)}' " +
                $"WHERE STT = {stt}");
        }

        public DataTable GetThongKeGear(string maHang, string gio,
            string docQRTable)
        {
            string sql =
                $"SELECT Gear, " +
                $"       COUNT(*)        AS SoTem, " +
                $"       SUM(SLTEMFCC)   AS TongSL " +
                $"FROM [{docQRTable}] " +
                $"WHERE MAHANGFCC = '{Esc(maHang)}' " +
                $"  AND GIO       = '{Esc(gio)}' " +
                $"GROUP BY Gear " +
                $"ORDER BY Gear";

            return _sql.LoadData1(_sql.B7R2_FCCdb, sql);
        }
        /// ------------------------------------------------------------
        // Thêm vào IDocQRRepository / DocQRRepository — dùng CHUNG cho mọi nơi cần ID pad
        public string GetIdMaHangPadded(string maHang)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                "SELECT STUFF('00000', 5-LEN(id)+1, LEN(id), id) " +
                $"FROM dbo.vFVN_PCTP_ItemCatalog WHERE code = '{Esc(maHang)}'");
            return raw.Trim(); // luôn "00123"
        }

        public bool KiemTraTemMa(string maHvn) => KiemTraTemMa(maHvn, GetDocQRTable());

        public bool KiemTraTemMa(string maHvn, string docQrTable)
        {
            if (string.IsNullOrWhiteSpace(maHvn)) return false;

            // Chỉ ghép HVN với tem FCC đang chờ trên cùng phiên QR.
            object pending = _sql.ExecuteScalar(
                _sql.B7R2_FCCdb,
                $@"SELECT TOP 1 ISNULL(MAHANGFCC, '')
                   FROM {Q(docQrTable)}
                   WHERE (LOTHVN IS NULL OR LOTHVN = '')
                   ORDER BY STT DESC");

            string maFcc = pending == null || pending == DBNull.Value
                ? string.Empty
                : pending.ToString().Trim();
            if (string.IsNullOrWhiteSpace(maFcc)) return false;

            // Chế độ IFS (appSettings PCTP.DeliveryPartCompare = IFS): mã khách -> Sales Part -> Inventory Part của IFS (migration 097/098).
            // MATCH / MISMATCH do IFS quyết định; NOT_FOUND (IFS chưa có cross reference) hoặc lỗi truy vấn thì rơi về bảng cũ bên dưới.
            // Mặc định LEGACY: chỉ bật sau khi MES.vw_FVN_ComparePartReconcile không còn dòng IFS_DIFFERENT.
            string ifsStatus = CheckDeliveryPartWithIfs(maHvn, maFcc);
            if (ifsStatus == "MATCH") return true;
            // MISMATCH: tem FCC không thuộc tập mã nhà máy hợp lệ của mã khách. MATCH_CONVERSION (migration 103): tem thuộc tập nhưng biến thể
            // cần / chưa rõ quy đổi đơn vị -> từ chối, không trừ tồn khi chưa xác nhận công thức quy đổi.
            if (ifsStatus == "MISMATCH" || ifsStatus == "MATCH_CONVERSION") return false;

            // Nếu mã FCC có ComparePart đang hoạt động, chỉ chấp nhận một trong
            // các PartNo được ánh xạ chính xác tới FCC đó. Không dùng TOP 1 vì
            // một PartNo có thể có nhiều mã FCC và một FCC có thể có nhiều alias.
            object mappedCount = _sql.ExecuteScalar(
                _sql.B7R2_FCCdb,
                @"SELECT COUNT(*)
                  FROM tbl_QR_ComparePart
                  WHERE IsActive = 1 AND PartNoCompare = @Fcc",
                new[] { new SqlParameter("@Fcc", SqlDbType.NVarChar, 100) { Value = maFcc } });
            int count = mappedCount == null || mappedCount == DBNull.Value
                ? 0
                : Convert.ToInt32(mappedCount);

            if (count > 0)
            {
                object exactMapping = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    @"SELECT COUNT(*)
                      FROM tbl_QR_ComparePart
                      WHERE IsActive = 1
                        AND PartNoCompare = @Fcc
                        AND REPLACE(LTRIM(RTRIM(PartNo)), '-', '') = @Hvn",
                    new[]
                    {
                        new SqlParameter("@Fcc", SqlDbType.NVarChar, 100) { Value = maFcc },
                        new SqlParameter("@Hvn", SqlDbType.NVarChar, 100) { Value = maHvn.Trim().Replace("-", "") }
                    });
                return exactMapping != null && exactMapping != DBNull.Value
                    && Convert.ToInt32(exactMapping) > 0;
            }

            // Tương thích dữ liệu cũ chưa cấu hình ComparePart: so khớp trực tiếp.
            return maFcc.Replace("-", "").Replace(" ", "")
                .Equals(maHvn.Trim().Replace("-", "").Replace(" ", ""), StringComparison.OrdinalIgnoreCase);
        }

        private static bool UseIfsPartCompare()
        {
            string mode = System.Configuration.ConfigurationManager.AppSettings["PCTP.DeliveryPartCompare"];
            return string.Equals((mode ?? string.Empty).Trim(), "IFS", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>MATCH / MISMATCH / MATCH_CONVERSION / NOT_FOUND từ MES.fn_FVN_DeliveryPartCheck; null khi chế độ LEGACY hoặc không hỏi được IFS.</summary>
        private string CheckDeliveryPartWithIfs(string maHvn, string maFcc)
        {
            if (!UseIfsPartCompare()) return null;
            try
            {
                object status = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    @"SELECT CheckStatus FROM MES.fn_FVN_DeliveryPartCheck(@Site, @Customer, @CustomerPart, @FactoryPart)",
                    new[]
                    {
                        new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode },
                        new SqlParameter("@Customer", SqlDbType.NVarChar, 30) { Value = _cfg.CustomerNo },
                        new SqlParameter("@CustomerPart", SqlDbType.NVarChar, 100) { Value = maHvn.Trim() },
                        new SqlParameter("@FactoryPart", SqlDbType.NVarChar, 100) { Value = maFcc.Trim() }
                    });
                string text = status == null || status == DBNull.Value ? null : status.ToString();
                return text == "MATCH" || text == "MISMATCH" || text == "MATCH_CONVERSION" ? text : null;
            }
            catch (Exception)
            {
                return null;
            }
        }

        public bool KiemTraTemSoLuong(string maHvn, int slTemHvn) => KiemTraTemSoLuong(maHvn, slTemHvn, GetDocQRTable());

        public bool KiemTraTemSoLuong(string maHvn, int slTemHvn, string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SLTEMFCC,0) " +
                $"FROM {Q(docQrTable)} " +
                $"WHERE (LOTHVN IS NULL OR LOTHVN = '')");

            if (!int.TryParse(raw, out int slFcc)) return false;
            return slFcc == slTemHvn;
        }

        public int GetTongSlDaBan(string maHang, string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SUM(SLTEMFCC),0) " +
                $"FROM {Q(docQrTable)} WHERE MAHANGFCC = '{Esc(maHang)}'");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public bool KiemTraOrderTrongPhieu(string order, string tmpTable)
        {
            if (string.IsNullOrWhiteSpace(order) || string.IsNullOrWhiteSpace(tmpTable)) return false;
            string raw = order.Trim();
            string noZero = raw.TrimStart('0');          // "01289" is stored as PO_NO = '1289'
            if (noZero.Length == 0) noZero = "0";

            // Order No on the Yamaha item card is the PO number of the phieu, i.e. column
            // PO_NO ("So PO" in the grid). CUA/TRUYEN hold the door/route (e.g. GA06) and
            // are NOT the order number. Compare without leading zeros on both sides so
            // '01290' (card) matches '1290' (PO_NO) and the other way round.
            object kq = _sql.ExecuteScalar(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(tmpTable)} " +
                "WHERE SUBSTRING(LTRIM(RTRIM(PO_NO)), PATINDEX('%[^0]%', LTRIM(RTRIM(PO_NO)) + '.'), 100) = @noZero",
                new SqlParameter[] {
                    new SqlParameter("@noZero", noZero)
                });
            return int.TryParse(kq?.ToString(), out int v) && v > 0;
        }

        public bool KiemTraTrungTemTong(string lotFcc, string soPhieu, string docQrTable)
        {
            string matchCondition = LotCodeHelper.BuildLotMatchSql("LOTFCC", "@lot");

            object kq = _sql.ExecuteScalar(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)} " +
                $"WHERE {matchCondition} AND SOPHIEU = @sophieu",
                new SqlParameter[] {
            new SqlParameter("@lot",     lotFcc),
            new SqlParameter("@sophieu", soPhieu)
                });
            return int.TryParse(kq?.ToString(), out int v) && v > 0;
        }

        public int GetSoLuongGiaoTheoMa(string maHang, string ifsTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SUM(SOLUONG),0) " +
                $"FROM {Q(ifsTable)} WHERE MAHANG = '{Esc(maHang)}'");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public void InsertFCC(DocQRCode item, string docQrTable,
            bool coGear = false)
        {
            string sql = coGear
                ? $"INSERT INTO {Q(docQrTable)} " +
                  $"(STT,LOTFCC,MAHANGFCC,MAFCC,SLTEMFCC,GIO,Gear,SOPHIEU) " +
                  $"VALUES ({item.STT},'{Esc(item.LotFCC)}','{Esc(item.MaHangFCC)}'," +
                  $"'{Esc(item.MaFCC)}',{item.SlTemFCC},'{Esc(item.Gio)}'," +
                  $"'{Esc(item.Gear)}','{Esc(item.SoPhieu)}')"
                : $"INSERT INTO {Q(docQrTable)} " +
                  $"(STT,LOTFCC,MAHANGFCC,MAFCC,SLTEMFCC,GIO,SOPHIEU) " +
                  $"VALUES ({item.STT},'{Esc(item.LotFCC)}','{Esc(item.MaHangFCC)}'," +
                  $"'{Esc(item.MaFCC)}',{item.SlTemFCC},'{Esc(item.Gio)}'," +
                  $"'{Esc(item.SoPhieu)}')";
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb, sql);
        }

        public void UpdateHVN(DocQRCode item, string docQrTable)
        {
            string sql =
                $"UPDATE {Q(docQrTable)} " +
                $"SET LOTHVN    = '{Esc(item.LotHVN)}', " +
                $"    MAHANGHVN = '{Esc(item.MaHangHVN)}', " +
                $"    SLTEMHVN  = {item.SlTemHVN}, " +
                $"    STATUS    = 1, " +
                $"    KETQUA    = '{Esc(item.KetQua)}' " +
                $"WHERE STT = {item.STT}";
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb, sql);
        }

        public void UpdateSlHvn(int stt, int slMoi, string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"UPDATE {Q(docQrTable)} SET SLTEMHVN = {slMoi} WHERE STT = {stt}");
        }

        public void Delete(int stt, string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"DELETE FROM {Q(docQrTable)} WHERE STT = {stt}");
        }

        public void DeleteAll(string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"DELETE FROM {Q(docQrTable)}");
        }

        private static DocQRCode MapRow(DataRow r) => new DocQRCode
        {
            STT = r["STT"] == DBNull.Value ? 0 : Convert.ToInt32(r["STT"]),
            LotFCC = r["LOTFCC"] == DBNull.Value ? "" : r["LOTFCC"].ToString(),
            MaHangFCC = r["MAHANGFCC"] == DBNull.Value ? "" : r["MAHANGFCC"].ToString(),
            MaFCC = r["MAFCC"] == DBNull.Value ? "" : r["MAFCC"].ToString(),
            SlTemFCC = r["SLTEMFCC"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLTEMFCC"]),
            LotHVN = r["LOTHVN"] == DBNull.Value ? "" : r["LOTHVN"].ToString(),
            MaHangHVN = r["MAHANGHVN"] == DBNull.Value ? "" : r["MAHANGHVN"].ToString(),
            SlTemHVN = r["SLTEMHVN"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLTEMHVN"]),
            Gio = r["GIO"] == DBNull.Value ? "" : r["GIO"].ToString(),
            KetQua = r["KETQUA"] == DBNull.Value ? "" : r["KETQUA"].ToString()
        };

        private static string Esc(string s) => (s ?? "").Replace("'", "''");
    }
}