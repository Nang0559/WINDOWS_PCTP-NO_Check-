using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.Common;
using PCTP.ClassSQL;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>
    /// Read-only lot-level supply for shortage simulation.
    /// Reads only the canonical MES inventory balance; StockTP is not an inventory source.
    /// FIFO key = LOT date, shift, LOT key (MES.ufn_FVN_FgLotFifoKey, migration 242), same as delivery.
    /// </summary>
    public sealed class DeliveryStockResolverFifo
    {
        private readonly string _connectionString;

        public DeliveryStockResolverFifo(string connectionString = null)
        {
            _connectionString = connectionString ?? SQLPROVIDER.GetConfiguredConnection();
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string để đọc tồn kho MES.");
        }

        public IList<StockLotBalance> Load(string siteCode, IEnumerable<string> factoryPartNos)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("SiteCode là bắt buộc.", nameof(siteCode));

            var parts = (factoryPartNos ?? Enumerable.Empty<string>())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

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
                cmd.CommandText = @"
SELECT PartNo, LotNo, MES.ufn_FVN_FgLotFifoKey(LotNo) AS FifoKey, FifoAvailableQty
FROM MES.vw_FVN_InventoryLotBalance
WHERE SiteCode=@site
  AND PartNo IN (" + string.Join(",", names) + @")
  AND FifoAvailableQty>0
ORDER BY FifoKey, LotNo, PartNo;";

                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);

                foreach (DataRow row in table.Rows)
                {
                    string partNo = Convert.ToString(row["PartNo"]).Trim();
                    string lotNo = Convert.ToString(row["LotNo"]).Trim();
                    if (string.IsNullOrWhiteSpace(partNo) || string.IsNullOrWhiteSpace(lotNo))
                        continue;

                    result.Add(new StockLotBalance(
                        partNo,
                        lotNo,
                        Convert.ToString(row["FifoKey"]),
                        Convert.ToInt32(Math.Floor(Convert.ToDecimal(row["FifoAvailableQty"], CultureInfo.InvariantCulture)))));
                }
            }

            return result
                // Candidate LOT without a validated FIFO key stays visible in shortage preview,
                // but must never sort ahead of a lot with a valid FIFO key.
                .OrderBy(x => string.IsNullOrWhiteSpace(x.FifoKey) ? 1 : 0)
                .ThenBy(x => x.FifoKey, StringComparer.Ordinal)
                .ThenBy(x => x.LotNo, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.PartNo, StringComparer.OrdinalIgnoreCase)
                .ToList();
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
