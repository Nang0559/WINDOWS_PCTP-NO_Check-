using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.Common;
using PCTP.ClassSQL;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>Read-only lot-level supply for shortage simulation. This preview follows the same oldest-LOT-first principle; FCC scan still selects the real variant at posting.</summary>
    public sealed class DeliveryStockResolverFifo
    {
        private readonly string _connectionString;

        public DeliveryStockResolverFifo(string connectionString = null)
        {
            _connectionString = connectionString ?? SQLPROVIDER.GetConfiguredConnection();
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string để đọc StockTP.");
        }

        public IList<StockLotBalance> Load(string siteCode, IEnumerable<string> factoryPartNos)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", nameof(siteCode));
            var parts = (factoryPartNos ?? Enumerable.Empty<string>())
                .Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var result = new List<StockLotBalance>();
            if (parts.Count == 0) return result;

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand { Connection = cn, CommandTimeout = 60 })
            {
                var names = new List<string>();
                for (int i = 0; i < parts.Count; i++)
                {
                    string name = "@part" + i;
                    names.Add(name);
                    cmd.Parameters.Add(name, SqlDbType.NVarChar, 100).Value = parts[i];
                }
                cmd.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode.Trim();
                cmd.CommandText = @"SELECT PART, LOT, SUM(SLCONLAI) AS Qty
FROM dbo.vFVN_STOCKTP
WHERE SiteCode=@site AND PART IN (" + string.Join(",", names) + @")
GROUP BY PART, LOT
HAVING SUM(SLCONLAI)>0";
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                foreach (DataRow row in table.Rows)
                {
                    string lot = Convert.ToString(row["LOT"]).Trim();
                    string key = LotCodeHelper.GetSearchKey(lot);
                    result.Add(new StockLotBalance(Convert.ToString(row["PART"]).Trim(), lot, key,
                        Convert.ToInt32(row["Qty"])));
                }
            }

            return result.OrderBy(x => string.IsNullOrWhiteSpace(x.FifoKey) ? x.LotNo : x.FifoKey,
                    StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.LotNo, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.PartNo, StringComparer.OrdinalIgnoreCase).ToList();
        }
    }

    public sealed class StockLotBalance
    {
        public string PartNo { get; private set; }
        public string LotNo { get; private set; }
        public string FifoKey { get; private set; }
        public int AvailableQty { get; set; }

        public StockLotBalance(string partNo, string lotNo, string fifoKey, int availableQty)
        {
            PartNo = partNo;
            LotNo = lotNo;
            FifoKey = fifoKey;
            AvailableQty = Math.Max(availableQty, 0);
        }
    }
}
