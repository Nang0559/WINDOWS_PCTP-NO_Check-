using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Shared.Common;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// Cấp phát/thu hồi số LOT khi bắn QR và truy vấn LOT tồn kho cho giao hàng.
    /// </summary>
    public sealed class PhieuLotRepository : SqlRepositoryBase, IPhieuLotRepository
    {
        private readonly ISiteContext _site;
        private readonly string _customerNo;

        protected override string AmbientSiteCode => _site.SiteCode;

        public PhieuLotRepository(PhieuSqlExecutor sql, IUnitOfWork unitOfWork, ISiteContext site = null, string customerNo = null) : base(sql, unitOfWork)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _customerNo = (customerNo ?? string.Empty).Trim();
        }

        public string GetLotNo(string maHang, int stt, int dem, int slGiao, PhieuTableSet tables)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return GetLotNo(maHang, stt, dem, slGiao, tables.DocQRTable, tables.TmpTable);
        }

        public string GetLotNo(string maHang, int stt, int dem, int slGiao, string docQRTable = "DOCQRCODE", string tmpTable = "TMPPHIEUGIAOHANG")
        {
            Db.ValidateTableName(docQRTable);
            Db.ValidateTableName(tmpTable);
            if (string.IsNullOrWhiteSpace(maHang) || stt <= 0 || slGiao <= 0) return string.Empty;

            // The procedure claims QR rows and marks them DG. Persist the LOT on
            // the exact TMP line before committing the same UOW transaction.
            // If the LOT update fails, QR status and TMP status are rolled back too.
            return InTransaction(() =>
            {
                DataTable dt = ExecuteStoredProcedure(
                    "Usp_Qrcode_Take_Lot2405",
                    new SqlParameter("@_MaFCC", maHang),
                    new SqlParameter("@_STTP", stt),
                    new SqlParameter("@_DeM", dem),
                    new SqlParameter("@_SLGIAO", slGiao),
                    new SqlParameter("@DOCQRTABLE", docQRTable),
                    new SqlParameter("@TMPTABLE", tmpTable));

                if (dt == null || dt.Rows.Count == 0) return string.Empty;

                // Cộng dồn theo LOT: nhiều lần đọc QR cùng một LOT phải ra MỘT thành phần "LOT-tổng SL"
                // (vd 3 tem x 100 -> LOT-300), giữ thứ tự xuất hiện đầu tiên. Làm ở đây (sau Trim) để vẫn
                // đúng khi SP trả mỗi dòng QR riêng hoặc LOTFCC chỉ khác nhau ký tự ẩn (CR/LF/TAB).
                var lotOrder = new List<string>();
                var lotQty = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
                foreach (DataRow row in dt.Rows)
                {
                    string lotFcc = NormalizeLotKey(row["LOTFCC"]?.ToString());
                    string fccText = row["FCC"]?.ToString()?.Trim() ?? string.Empty;
                    if (string.IsNullOrWhiteSpace(lotFcc) || string.IsNullOrWhiteSpace(fccText)
                        || !long.TryParse(fccText, System.Globalization.NumberStyles.Integer,
                                          System.Globalization.CultureInfo.InvariantCulture, out long fcc))
                        throw new InvalidOperationException("Stored procedure returned an invalid LOT component.");

                    long current;
                    if (lotQty.TryGetValue(lotFcc, out current))
                        lotQty[lotFcc] = current + fcc;
                    else
                    {
                        lotQty[lotFcc] = fcc;
                        lotOrder.Add(lotFcc);
                    }
                }

                // Server đã claim QR: tổng LOT phải đúng SL dòng giao, lệch thì rollback cả claim.
                long lotTotal = 0;
                foreach (long qty in lotQty.Values) lotTotal = checked(lotTotal + qty);
                if (lotTotal != slGiao)
                    throw new InvalidOperationException(
                        $"QTY_MISMATCH: tổng LOT {lotTotal} khác SL giao {slGiao} (STT={stt}, MAHANG={maHang}).");

                var parts = new List<string>();
                foreach (string key in lotOrder)
                    parts.Add(key + "-" + lotQty[key].ToString(System.Globalization.CultureInfo.InvariantCulture));

                string lot = string.Join(",", parts);
                int updated;
                try
                {
                    updated = ExecuteNonQuery(
                        $"UPDATE [{tmpTable}] SET LOT = @lot WHERE STT = @stt AND MAHANG = @ma AND SOLUONG = @qty AND ISNULL(LOT, '') = ''",
                        new SqlParameter("@lot", lot),
                        new SqlParameter("@stt", stt),
                        new SqlParameter("@ma", maHang),
                        new SqlParameter("@qty", slGiao));
                }
                catch (SqlException ex) when (ex.Number == 8152)
                {
                    throw new InvalidOperationException(DiagnoseLotTruncation(ex, tmpTable, lot, stt, maHang), ex);
                }

                if (updated != 1)
                    throw new InvalidOperationException(
                        $"Không thể ghi LOT vào đúng một dòng TMP. STT={stt}, MAHANG={maHang}, SOLUONG={slGiao}, affected={updated}.");

                return lot;
            });
        }

        /// <summary>Bỏ khoảng trắng và ký tự điều khiển (CR/LF/TAB) do máy đọc QR để lại ở đầu/cuối LOT.</summary>
        private static string NormalizeLotKey(string lot)
        {
            if (string.IsNullOrEmpty(lot)) return string.Empty;
            return lot.Replace("\r", string.Empty).Replace("\n", string.Empty).Replace("\t", string.Empty).Trim();
        }

        /// <summary>
        /// SQL Server 2016 RTM không báo tên cột khi lỗi 8152, nên tự tra độ dài cột LOT của bảng TMP
        /// và so với chuỗi LOT ghép vừa tính để người dùng thấy ngay cột nào bị tràn.
        /// </summary>
        private string DiagnoseLotTruncation(SqlException original, string tmpTable, string lot, int stt, string maHang)
        {
            try
            {
                DataTable dt = LoadData(
                    @"SELECT CASE WHEN c.max_length = -1 THEN 2147483647
                                  WHEN ty.name IN ('nvarchar','nchar') THEN c.max_length / 2
                                  ELSE c.max_length END AS DSTLEN
                      FROM sys.columns c
                      JOIN sys.types ty ON ty.user_type_id = c.user_type_id
                      WHERE c.object_id = OBJECT_ID(@tbl) AND c.name = 'LOT'",
                    new SqlParameter("@tbl", SqlDbType.NVarChar, 300) { Value = "dbo." + tmpTable });

                if (dt.Rows.Count > 0)
                {
                    int max = Convert.ToInt32(dt.Rows[0]["DSTLEN"]);
                    if (lot.Length > max)
                        return "Cột bị tràn: " + tmpTable + ".LOT" + Environment.NewLine +
                               "Chuỗi LOT ghép dài " + lot.Length + " ký tự > độ dài cột " + max + "." + Environment.NewLine +
                               "(Mã hàng " + maHang + ", STT " + stt + ", LOT = " + lot + ")";
                }
                return original.Message + " [" + tmpTable + ".LOT: LOT dài " + lot.Length +
                       " ký tự, không vượt cột LOT; lỗi có thể do trigger hoặc cột khác trong bảng. MAHANG=" + maHang + ", STT=" + stt + "]";
            }
            catch (Exception diagEx)
            {
                return original.Message + " [không chẩn đoán được cột: " + diagEx.Message + "]";
            }
        }

        public void CapNhapLotTmpPhieu(int stt, string lot, string tenBan)
        {
            if (stt <= 0 || string.IsNullOrWhiteSpace(lot)) return;
            Db.ValidateTableName(tenBan);
            Db.ExecuteNonQuery(
                $"UPDATE [{tenBan}] SET LOT = @lot WHERE STT = @stt",
                new SqlParameter("@lot", lot),
                new SqlParameter("@stt", stt));
        }

        public void LayLaiLotNo(int stt, PhieuTableSet tables)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            LayLaiLotNo(stt, tables.TmpTable, tables.DocQRTable);
        }

        public void LayLaiLotNo(int stt, string tenBan, string docQRTable)
        {
            if (stt <= 0) return;
            Db.ValidateTableName(tenBan);
            Db.ValidateTableName(docQRTable);
            InTransaction(() => LayLaiLotNoCore(stt, tenBan, docQRTable));
        }

        private void LayLaiLotNoCore(int stt, string tenBan, string docQRTable)
        {
            int linkedQrCount = Convert.ToInt32(ExecuteScalar(
                $"SELECT COUNT(*) FROM [{docQRTable}] WHERE ISNULL(STTBAN, 0) = @stt",
                new SqlParameter("@stt", stt)) ?? 0);
            if (linkedQrCount <= 0) return;

            ExecuteNonQuery(
                $"UPDATE [{tenBan}] SET LOT = '', STATUS = 'NG', STATUSDOC = 'NG', TTPHIEU = NULL WHERE STT = @stt",
                new SqlParameter("@stt", stt));
            ExecuteNonQuery(
                $"UPDATE [{docQRTable}] SET GIO = NULL, KETQUA = 'NG', STTBAN = NULL WHERE ISNULL(STTBAN, 0) = @stt",
                new SqlParameter("@stt", stt));
        }

        public DataTable LoadGhepLot(string tenBan, string ifsTable)
            => LoadGhepLot(tenBan, ifsTable, false);

        public DataTable LoadGhepLot(string tmpTable, string ifsTable, bool useGear, string configuredTmpTable = null, string viewTablePrefix = null)
        {
            Db.ValidateTableName(tmpTable);
            if (!useGear) Db.ValidateTableName(ifsTable);
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@TMPTABLE", tmpTable),
                new SqlParameter("@USEGEAR", useGear)
            };
            if (!string.IsNullOrWhiteSpace(ifsTable))
                parameters.Add(new SqlParameter("@IFSTABLE", ifsTable));
            if (useGear)
            {
                Db.ValidateTableName(configuredTmpTable);
                Db.ValidateTableName(viewTablePrefix);
                parameters.Add(new SqlParameter("@EXPECTEDTMPTABLE", configuredTmpTable));
                parameters.Add(new SqlParameter("@VIEWTABLEPREFIX", viewTablePrefix));
            }
            return ExecuteStoredProcedure("Usp_Qrcode_gheplot", parameters.ToArray());
        }

        // Compatibility adapter: all Gear requests now execute the unified procedure.
        public DataTable LoadGhepLotYMVN(string tmpTable, string configuredTmpTable, string viewTablePrefix)
            => LoadGhepLot(tmpTable, null, true, configuredTmpTable, viewTablePrefix);

        public DataTable GetDanhSachLotTuKho(string maHang)
        {
            if (string.IsNullOrWhiteSpace(_customerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo cho Site; không thể tra LOT theo mã khách.");
            // MAHANG là mã KHÁCH; hiển thị LOT từ toàn bộ tập PartNo hợp lệ.
            // Chọn LOT không tự chốt biến thể; FCC scan xác nhận PartNo thực tế.
            var resolver = new DeliveryStockPartResolver();
            var candidates = resolver.ResolveCandidates(_site.SiteCode, _customerNo, maHang)
                .Where(x => x.IsUsable)
                .Select(x => x.StockPartNo)
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (candidates.Count == 0)
            {
                System.Diagnostics.Trace.TraceWarning("GetDanhSachLotTuKho: " + resolver.Resolve(_site.SiteCode, _customerNo, maHang).Message);
                return new DataTable();
            }
            return LoadLotsByFactoryParts(candidates);
        }

        /// <summary>FIFO session calls this with a confirmed factory Inventory PartNo; do not resolve it as CustomerPartNo.</summary>
        public DataTable GetDanhSachLotTuKhoByFactoryPart(string factoryPartNo)
        {
            if (string.IsNullOrWhiteSpace(factoryPartNo)) return new DataTable();
            return LoadLotsByFactoryParts(new List<string> { factoryPartNo.Trim() });
        }

        private DataTable LoadLotsByFactoryParts(IList<string> factoryPartNos)
        {
            var candidates = (factoryPartNos ?? new List<string>())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (candidates.Count == 0) return new DataTable();

            const int minLotLen = PCTP.Common.LotCodeHelper.LEN_LEGACY_KEY;
            var names = new List<string>();
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode }
            };
            for (int i = 0; i < candidates.Count; i++)
            {
                string name = "@part" + i;
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.NVarChar, 100) { Value = candidates[i] });
            }

            // SQL chỉ gom theo LOT nguyên văn; khóa gom tồn và thứ tự FIFO do LotContext quyết định
            // theo layout đã publish (không còn LEFT(LOT,20|13) / SUBSTRING(LOTKEY,12,1) cố định).
            string sql = $@"
SELECT PART, LOT, SUM(ISNULL(SLCONLAI, 0)) AS SLCONLAI, SUM(ISNULL(SLXUAT, 0)) AS SLXUAT, MIN(NAME) AS NAME
FROM MES.vw_FVN_FgLotRegister
WHERE SiteCode = @site AND PART IN ({string.Join(",", names)})
  AND ISNULL(SLCONLAI, 0) > 0 AND LEN(ISNULL(LOT, '')) >= {minLotLen}
GROUP BY PART, LOT;";
            DataTable raw = Db.LoadData(sql, parameters.ToArray());
            var ctx = new PCTP.Common.LotContext(_site.SiteCode, "FG", PCTP.Common.LotNoLayoutAmbient.Current);
            return BuildFifoLotTable(raw, ctx);
        }

        /// <summary>
        /// Gom các dòng tồn theo (PART, khóa LOT theo layout) và xếp FIFO: ngày sản xuất, rồi ca (0..3 trước), rồi khóa LOT.
        /// Cột trả về giữ nguyên hợp đồng cũ: LOT, SLCONLAI, SLXUAT, PART, NAME, FIFO_RANK, FIFO_REQUIRED.
        /// </summary>
        internal static DataTable BuildFifoLotTable(DataTable raw, PCTP.Common.LotContext ctx)
        {
            var result = new DataTable();
            result.Columns.Add("LOT", typeof(string));
            result.Columns.Add("SLCONLAI", typeof(decimal));
            result.Columns.Add("SLXUAT", typeof(decimal));
            result.Columns.Add("PART", typeof(string));
            result.Columns.Add("NAME", typeof(string));
            result.Columns.Add("FIFO_RANK", typeof(int));
            result.Columns.Add("FIFO_REQUIRED", typeof(bool));
            if (raw == null || raw.Rows.Count == 0) return result;

            var groups = new Dictionary<string, FifoLotGroup>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow r in raw.Rows)
            {
                string lot = Convert.ToString(r["LOT"]);
                string stockKey, dateCode;
                int shiftRank;
                if (!ctx.TryGetFifoKey(lot, out stockKey, out dateCode, out shiftRank)) continue;

                string part = Convert.ToString(r["PART"]);
                string gk = part + "\u0001" + stockKey;
                FifoLotGroup g;
                if (!groups.TryGetValue(gk, out g))
                {
                    g = new FifoLotGroup { Part = part, Key = stockKey, DateCode = dateCode, ShiftRank = shiftRank, Display = lot.Trim() };
                    groups.Add(gk, g);
                }
                else if (string.CompareOrdinal(lot.Trim(), g.Display) < 0)
                {
                    g.Display = lot.Trim();
                }
                g.Remaining += r["SLCONLAI"] == DBNull.Value ? 0m : Convert.ToDecimal(r["SLCONLAI"]);
                g.Issued += r["SLXUAT"] == DBNull.Value ? 0m : Convert.ToDecimal(r["SLXUAT"]);
                string name = r["NAME"] == DBNull.Value ? null : Convert.ToString(r["NAME"]);
                if (name != null && (g.Name == null || string.Compare(name, g.Name, StringComparison.OrdinalIgnoreCase) < 0))
                    g.Name = name;
            }

            foreach (var byPart in groups.Values.GroupBy(x => x.Part, StringComparer.OrdinalIgnoreCase).OrderBy(x => x.Key, StringComparer.OrdinalIgnoreCase))
            {
                int rank = 0;
                foreach (FifoLotGroup g in byPart
                    .OrderBy(x => x.DateCode, StringComparer.Ordinal)
                    .ThenBy(x => x.ShiftRank)
                    .ThenBy(x => x.Key, StringComparer.Ordinal))
                {
                    rank++;
                    result.Rows.Add(g.Display, g.Remaining, g.Issued, g.Part, g.Name == null ? (object)DBNull.Value : g.Name, rank, true);
                }
            }
            return result;
        }

        private sealed class FifoLotGroup
        {
            public string Part, Key, DateCode, Display, Name;
            public int ShiftRank;
            public decimal Remaining, Issued;
        }

        public DataTable TakeLotYMVN(string tmpTable, string docQRTable, bool isLoaiSP)
        {
            Db.ValidateTableName(tmpTable);
            Db.ValidateTableName(docQRTable);
            var ds = Db.ExecuteStoredProcedureDataSet(
                "Usp_Qrcode_Take_LotYMVN2405",
                new SqlParameter("@TMPTABLE", tmpTable),
                new SqlParameter("@DOCQRTABLE", docQRTable),
                new SqlParameter("@ISLOAISP", isLoaiSP ? 1 : 0));
            return ds.Tables.Count > 0 ? ds.Tables[0] : new DataTable();
        }
    }
}