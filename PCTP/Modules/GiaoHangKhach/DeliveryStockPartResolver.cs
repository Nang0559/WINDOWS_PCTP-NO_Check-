using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>
    /// Điểm duy nhất dịch mã khách hàng → mã nhà máy khi giao hàng (MES.fn_FVN_StockPartOfCustomerPart, migration 101) và đọc tồn kho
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
            string key = site + "|" + (customerNo ?? string.Empty).Trim() + "|" + part;
            StockPartResolution hit;
            if (_cache.TryGetValue(key, out hit)) return hit;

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
                StockPartResolution result = StockPartResolution.FromRow(part, table.Rows.Count > 0 ? table.Rows[0] : null);
                _cache[key] = result;
                return result;
            }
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
                cmd.CommandText = "SELECT PART, ISNULL(SUM(SLCONLAI),0) AS TONG_TON FROM dbo.vFVN_STOCKTP WHERE SiteCode = @site AND PART IN (" +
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

        private static string NullIfBlank(string value) { return string.IsNullOrWhiteSpace(value) ? null : value.Trim(); }
    }
}
