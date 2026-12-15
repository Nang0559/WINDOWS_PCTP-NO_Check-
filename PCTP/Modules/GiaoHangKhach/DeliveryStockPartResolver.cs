using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>
    /// Điểm dùng chung dịch mã khách → tập mã Inventory Part (IFS default + MES variants) và đọc tồn kho
    /// theo mã nhà máy. Truy vấn tham số hoá, chỉ đọc. Kết quả tra mã được nhớ trong đối tượng (một lần mở màn hình / một lần tải đơn);
    /// dùng <see cref="Reset"/> khi IFS vừa đồng bộ lại.
    /// </summary>
    public sealed class DeliveryStockPartResolver
    {
        private readonly string _connectionString;
        private readonly Dictionary<string, StockPartResolution> _cache = new Dictionary<string, StockPartResolution>(StringComparer.OrdinalIgnoreCase);

        public DeliveryStockPartResolver() : this(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()) { }

        public DeliveryStockPartResolver(string connectionString)
        {
            if (string.IsNullOrWhiteSpace(connectionString)) throw new ArgumentException("Thiếu chuỗi kết nối.", "connectionString");
            _connectionString = connectionString;
        }

        public void Reset() { _cache.Clear(); }

        /// <param name="customerNo">Khách của đơn (IFS CUSTOMER_NO). Rỗng = mọi khách (nhiều khách cùng mã khác nhà máy thì AMBIGUOUS).</param>
        public StockPartResolution Resolve(string siteCode, string customerNo, string customerPartNo)
        {
            string site = Require(siteCode);
            string part = (customerPartNo ?? string.Empty).Trim();
            if (part.Length == 0) return StockPartResolution.NotResolved(part);
            if (NullIfBlank(customerNo) == null) return StockPartResolution.CustomerScopeRequired(part);
            string key = site + "|" + (customerNo ?? string.Empty).Trim() + "|" + part;
            StockPartResolution hit;
            if (_cache.TryGetValue(key, out hit)) return hit;

            var candidates = ResolveCandidates(site, customerNo, part);
            var distinctParts = candidates.Select(x => x.StockPartNo)
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();

            StockPartResolution result;
            if (distinctParts.Count > 0)
            {
                var distinctCatalogs = candidates.Select(x => x.CatalogNo)
                    .Where(x => !string.IsNullOrWhiteSpace(x))
                    .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
                bool catalogAmbiguous = candidates.Any(x => x.CatalogCount > 1);
                string stockPart = distinctParts.Count == 1 ? distinctParts[0] : null;
                string sourceKind = distinctParts.Count == 1
                    ? candidates.First(x => string.Equals(x.StockPartNo, stockPart, StringComparison.OrdinalIgnoreCase)).SourceKind
                    : "CROSS_REF";
                string conversion = distinctParts.Count == 1
                    ? candidates.Where(x => string.Equals(x.StockPartNo, stockPart, StringComparison.OrdinalIgnoreCase))
                        .Any(x => string.Equals(x.QtyConversion, "REQUIRED", StringComparison.OrdinalIgnoreCase))
                            ? "REQUIRED"
                            : candidates.Where(x => string.Equals(x.StockPartNo, stockPart, StringComparison.OrdinalIgnoreCase))
                                .Any(x => string.Equals(x.QtyConversion, "UNKNOWN", StringComparison.OrdinalIgnoreCase))
                                    ? "UNKNOWN" : "NONE"
                    : "NONE";

                var table = new DataTable();
                foreach (string column in new[] { "ResolveStatus", "SourceKind", "StockPartNo", "CatalogNo", "QtyConversion" })
                    table.Columns.Add(column, typeof(string));
                table.Columns.Add("CandidateCount", typeof(int));
                table.Rows.Add(distinctParts.Count == 1 ? StockPartResolution.Unique : StockPartResolution.Ambiguous,
                    sourceKind, (object)stockPart ?? DBNull.Value,
                    distinctCatalogs.Count == 1 && !catalogAmbiguous ? (object)distinctCatalogs[0] : DBNull.Value,
                    conversion, distinctParts.Count);
                result = StockPartResolution.FromRow(part, table.Rows[0]);
            }
            else
            {
                /* Preserve 101's specific NOT_FOUND / INVENTORY_PART_MISSING diagnostics when no candidate exists. */
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(
                    "SELECT ResolveStatus, SourceKind, StockPartNo, CatalogNo, CandidateCount, QtyConversion " +
                    "FROM MES.fn_FVN_StockPartOfCustomerPart(@SiteCode, @CustomerNo, @CustomerPartNo)", cn) { CommandTimeout = 60 })
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                    cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = (object)NullIfBlank(customerNo) ?? DBNull.Value;
                    cmd.Parameters.Add("@CustomerPartNo", SqlDbType.NVarChar, 100).Value = part;
                    var table = new DataTable();
                    new SqlDataAdapter(cmd).Fill(table);
                    result = StockPartResolution.FromRow(part, table.Rows.Count > 0 ? table.Rows[0] : null);
                }
            }
            _cache[key] = result;
            return result;
        }

        /// <summary>
        /// Mọi mã NHÀ MÁY (biến thể) mà một mã khách có thể giao bằng (MES.fn_FVN_StockPartCandidates, migration 102). Mỗi biến thể là một Sales Part
        /// riêng trong IFS. Quy tắc: một dòng giao chỉ một mã nhà máy, FIFO trong từng biến thể, mã trên tem FCC chọn biến thể.
        /// Mã cần quy đổi đơn vị (<see cref="StockPartCandidate.IsUsable"/> = false) vẫn được trả về để người gọi báo rõ, không tự nhân hệ số.
        /// </summary>
        public IList<StockPartCandidate> ResolveCandidates(string siteCode, string customerNo, string customerPartNo)
        {
            if (NullIfBlank(customerNo) == null) return new List<StockPartCandidate>();
            string site = Require(siteCode);
            string part = (customerPartNo ?? string.Empty).Trim();
            var list = new List<StockPartCandidate>();
            if (part.Length == 0) return list;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT StockPartNo, CatalogNo, CatalogCount, SourceKind, QtyConversion FROM MES.fn_FVN_StockPartCandidates(@SiteCode, @CustomerNo, @CustomerPartNo) ORDER BY StockPartNo", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = (object)NullIfBlank(customerNo) ?? DBNull.Value;
                cmd.Parameters.Add("@CustomerPartNo", SqlDbType.NVarChar, 100).Value = part;
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                foreach (DataRow r in table.Rows)
                    list.Add(new StockPartCandidate(part, Convert.ToString(r["StockPartNo"]).Trim(),
                        r["CatalogNo"] == DBNull.Value ? null : Convert.ToString(r["CatalogNo"]).Trim(),
                        Convert.ToString(r["SourceKind"]), Convert.ToString(r["QtyConversion"]),
                        r["CatalogCount"] == DBNull.Value ? 0 : Convert.ToInt32(r["CatalogCount"])));
            }
            return list;
        }

        /// <summary>
        /// Resolve a saved allocation LOT to one factory Inventory Part using positive StockTP.
        /// Every token in a composite LOT must resolve and all tokens must have the same PartNo.
        /// </summary>
        public string ResolveFactoryPartForLot(string siteCode, string lotText)
        {
            string site = Require(siteCode);
            var allocations = PCTP.Common.LotCodeHelper.ParseCompositeLotTolerant(lotText, null);
            if (allocations.Count == 0 || allocations.Any(x => !x.IsValid))
                return null;

            string resolvedPart = null;
            foreach (var allocation in allocations)
            {
                string lotKey = PCTP.Common.LotCodeHelper.GetSearchKey(allocation.LotNo);
                if (string.IsNullOrWhiteSpace(lotKey) || lotKey.Length < PCTP.Common.LotCodeHelper.LEN_LEGACY_KEY)
                    return null;

                object raw;
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(
                    @"WITH exactStock AS
                      (
                          SELECT PART FROM MES.vw_FVN_FgLotRegister
                          WHERE SiteCode = @Site AND LOT = @LotKey AND ISNULL(SLCONLAI, 0) > 0
                      ),
                      stockMatches AS
                      (
                          SELECT PART FROM exactStock
                          UNION ALL
                          SELECT s.PART
                          FROM MES.vw_FVN_FgLotRegister AS s
                          WHERE s.SiteCode = @Site AND ISNULL(s.SLCONLAI, 0) > 0
                            AND NOT EXISTS (SELECT 1 FROM exactStock)
                            AND LEFT(s.LOT, LEN(@LotKey)) = @LotKey
                      )
                      SELECT CASE WHEN COUNT(DISTINCT PART) = 1 THEN MIN(PART) ELSE NULL END
                      FROM stockMatches", cn) { CommandTimeout = 60 })
                {
                    cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site;
                    cmd.Parameters.Add("@LotKey", SqlDbType.NVarChar, 100).Value = lotKey;
                    cn.Open();
                    raw = cmd.ExecuteScalar();
                }

                string partNo = raw == null || raw == DBNull.Value ? null : Convert.ToString(raw).Trim();
                if (string.IsNullOrWhiteSpace(partNo))
                    return null;

                if (resolvedPart != null &&
                    !string.Equals(NormalizePartCode(resolvedPart), NormalizePartCode(partNo), StringComparison.OrdinalIgnoreCase))
                    return null;

                resolvedPart = partNo;
            }

            return resolvedPart;
        }

        /// <summary>Tra nhiều mã khách một lượt; trả về mọi mã (kể cả không dùng được) để người gọi liệt kê lỗi cùng lúc.</summary>
        public Dictionary<string, StockPartResolution> ResolveMany(string siteCode, string customerNo, IEnumerable<string> customerPartNos)
        {
            var result = new Dictionary<string, StockPartResolution>(StringComparer.OrdinalIgnoreCase);
            foreach (string part in (customerPartNos ?? Enumerable.Empty<string>())
                .Where(p => !string.IsNullOrWhiteSpace(p)).Select(p => p.Trim()).Distinct(StringComparer.OrdinalIgnoreCase))
                result[part] = Resolve(siteCode, customerNo, part);
            return result;
        }

        /// <summary>Tồn kho (tổng SLCONLAI) theo MÃ NHÀ MÁY của một Site. Chỉ đọc, tham số hoá.</summary>
        public Dictionary<string, int> StockOnHand(string siteCode, IEnumerable<string> stockPartNos, bool onlyPositive)
        {
            string site = Require(siteCode);
            var parts = (stockPartNos ?? Enumerable.Empty<string>())
                .Where(p => !string.IsNullOrWhiteSpace(p)).Select(p => p.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var map = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            if (parts.Count == 0) return map;

            var names = new List<string>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand { Connection = cn, CommandTimeout = 60 })
            {
                for (int i = 0; i < parts.Count; i++)
                {
                    names.Add("@p" + i);
                    cmd.Parameters.Add("@p" + i, SqlDbType.NVarChar, 100).Value = parts[i];
                }
                cmd.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                cmd.CommandText = "SELECT PART, ISNULL(SUM(SLCONLAI),0) AS TONG_TON FROM MES.vw_FVN_FgLotRegister WHERE SiteCode = @site AND PART IN (" +
                    string.Join(",", names) + ")" + (onlyPositive ? " AND SLCONLAI > 0" : string.Empty) + " GROUP BY PART";
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                foreach (DataRow row in table.Rows)
                    map[Convert.ToString(row["PART"]).Trim()] = Convert.ToInt32(row["TONG_TON"]);
            }
            return map;
        }

        private static string Require(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim();
        }

        private static string NormalizePartCode(string value)
        {
            return (value ?? string.Empty).Trim().Replace("-", string.Empty).Replace(" ", string.Empty).ToUpperInvariant();
        }
        private static string NullIfBlank(string value) { return string.IsNullOrWhiteSpace(value) ? null : value.Trim(); }
    }

    /// <summary>Một biến thể (mã nhà máy) của một mã khách. <see cref="IsUsable"/> chỉ khi không cần / chưa rõ quy đổi đơn vị.</summary>
    public sealed class StockPartCandidate
    {
        public string CustomerPartNo { get; private set; }
        public string StockPartNo { get; private set; }
        public string CatalogNo { get; private set; }
        public string SourceKind { get; private set; }
        public string QtyConversion { get; private set; }
        public int CatalogCount { get; private set; }
        public bool IsUsable { get { return string.Equals(SourceKind, "CROSS_REF", StringComparison.OrdinalIgnoreCase) && CatalogCount == 1 && !string.IsNullOrWhiteSpace(CatalogNo) && string.Equals(QtyConversion, "NONE", StringComparison.OrdinalIgnoreCase); } }

        public StockPartCandidate(string customerPartNo, string stockPartNo, string catalogNo, string sourceKind, string qtyConversion, int catalogCount = 1)
        {
            CustomerPartNo = customerPartNo; StockPartNo = stockPartNo; CatalogNo = catalogNo;
            SourceKind = sourceKind; QtyConversion = qtyConversion ?? "UNKNOWN"; CatalogCount = catalogCount;
        }
    }
}
