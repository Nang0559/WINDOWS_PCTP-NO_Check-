using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// CNK-time FIFO validator. Unlike the legacy validation entry point,
    /// this validator considers only delivery rows that still own a current QR
    /// record through DOCQR.STTBAN.
    /// </summary>
    internal sealed class PhieuCurrentQrFifoValidationRepository : SqlRepositoryBase
    {
        private readonly ISiteContext _site;
        private readonly string _customerNo;
        private readonly bool _fifoPerGear;

        protected override string AmbientSiteCode => _site.SiteCode;

        public PhieuCurrentQrFifoValidationRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null, string customerNo = null, bool fifoPerGear = false)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _customerNo = (customerNo ?? string.Empty).Trim();
            _fifoPerGear = fifoPerGear;
        }

        public List<FifoViolation> Check(string tmpTable, string docQRTable)
        {
            Db.ValidateTableName(tmpTable);
            Db.ValidateTableName(docQRTable);

            var result = new List<FifoViolation>();

            // CNK FIFO scope is defined by the QR linkage, not by GridView focus
            // and not by MAHANG/SOLUONG. A row with no current QR must not consume
            // FIFO allocation and must not generate a FIFO violation.
            DataTable selectedRows = LoadData($@"
SELECT
    tmp.STT,
    tmp.MAHANG AS MaHang,
    tmp.LOT AS LotDaChon,
    ISNULL(tmp.SOLUONG, 0) AS SoLuong
FROM [{tmpTable}] tmp
WHERE ISNULL(tmp.STATUS, '') NOT IN ('NG', 'OK')
  AND ISNULL(tmp.LOT, '') <> ''
  AND EXISTS
  (
      SELECT 1
      FROM [{docQRTable}] qr
      WHERE ISNULL(qr.STTBAN, 0) = tmp.STT
  )
ORDER BY tmp.MAHANG, tmp.STT; ");

            // Order MAHANG is CustomerPartNo; the selected LOT identifies the actual factory Inventory Part.
            // Resolve by LOT so multiple allowed variants are not collapsed into an ambiguous customer-code lookup.
            var resolver = new DeliveryStockPartResolver();
            var enforced = new HashSet<string>(
                LoadData(@"SELECT PartNo FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND ISNULL(EnforceFifo, 0) = 1")
                    .AsEnumerable().Select(r => (r["PartNo"]?.ToString() ?? string.Empty).Trim()),
                StringComparer.OrdinalIgnoreCase);

            var resolvedRows = selectedRows.AsEnumerable()
                .Select(r =>
                {
                    string customerPart = (r["MaHang"]?.ToString() ?? string.Empty).Trim();
                    string factoryPart = resolver.ResolveFactoryPartForLot(
                        _site.SiteCode, r["LotDaChon"]?.ToString() ?? string.Empty);
                    bool allowed = !string.IsNullOrWhiteSpace(factoryPart)
                        && resolver.ResolveCandidates(_site.SiteCode, _customerNo, customerPart)
                            .Any(x => x != null && x.IsUsable
                                && string.Equals(x.StockPartNo, factoryPart, StringComparison.OrdinalIgnoreCase));
                    return new { Row = r, FactoryPartNo = factoryPart, IsAllowed = allowed };
                })
                .ToList();

            foreach (var unresolved in resolvedRows.Where(x => !x.IsAllowed))
            {
                result.Add(new FifoViolation
                {
                    Stt = SafeInt(unresolved.Row["STT"]),
                    MaHang = (unresolved.Row["MaHang"]?.ToString() ?? string.Empty).Trim(),
                    LotDaChon = unresolved.Row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                    LotDungRaPhaiChon = "LOT chưa xác định duy nhất PartNo hoặc PartNo không thuộc mapping IFS/MES của mã khách",
                    SlotIdDungRaPhaiChon = 0,
                    SoLuong = SafeInt(unresolved.Row["SoLuong"])
                });
                System.Diagnostics.Trace.TraceWarning("FIFO: LOT không resolve được mã nhà máy hợp lệ cho mã khách: " +
                    (unresolved.Row["MaHang"]?.ToString() ?? string.Empty) + " / " +
                    (unresolved.Row["LotDaChon"]?.ToString() ?? string.Empty));
            }

            foreach (var partGroup in resolvedRows
                .Where(x => x.IsAllowed && enforced.Contains(x.FactoryPartNo))
                .GroupBy(x => x.FactoryPartNo, x => x.Row, StringComparer.OrdinalIgnoreCase)
                .OrderBy(g => g.Key, StringComparer.OrdinalIgnoreCase))
            {
                string stockPart = partGroup.Key;   // mã NHÀ MÁY: tìm tồn và xếp FIFO

                DataTable fifoRows = LoadData($@"
SELECT
    CASE WHEN LEN(LOT) >= 20 THEN LEFT(LOT, 20) ELSE LEFT(LOT, 13) END AS LOTKEY,
    MIN(LOT) AS LOTDISPLAY,
    SUM(ISNULL(SLCONLAI, 0)) AS SLCONLAI
FROM MES.vw_FVN_FgLotRegister
WHERE SiteCode = @site
  AND PART = @ma
  AND ISNULL(SLCONLAI, 0) > 0
  AND LEN(ISNULL(LOT, '')) >= 13
GROUP BY PART, CASE WHEN LEN(LOT) >= 20 THEN LEFT(LOT, 20) ELSE LEFT(LOT, 13) END
ORDER BY
    LEFT(LOTKEY, 6),
    CASE SUBSTRING(LOTKEY, 12, 1)
        WHEN '0' THEN 0
        WHEN '1' THEN 1
        WHEN '2' THEN 2
        WHEN '3' THEN 3
        ELSE 9
    END,
    LOTKEY;",
                    new SqlParameter("@ma", stockPart));

                var fifo = fifoRows.AsEnumerable()
                    .Select(r => new FifoStockLine
                    {
                        Key = r["LOTKEY"]?.ToString()?.Trim() ?? string.Empty,
                        Display = r["LOTDISPLAY"]?.ToString()?.Trim() ?? string.Empty,
                        Stock = r["SLCONLAI"] == DBNull.Value
                            ? 0
                            : Convert.ToInt32(r["SLCONLAI"])
                    })
                    .Where(x => !string.IsNullOrEmpty(x.Key) && x.Stock > 0)
                    .ToList();

                if (fifo.Count == 0)
                {
                    foreach (DataRow row in partGroup)
                    {
                        result.Add(new FifoViolation
                        {
                            Stt = SafeInt(row["STT"]),
                            MaHang = (row["MaHang"]?.ToString() ?? string.Empty).Trim(),
                            LotDaChon = row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                            LotDungRaPhaiChon = string.Empty,
                            SlotIdDungRaPhaiChon = 0,
                            SoLuong = SafeInt(row["SoLuong"])
                        });
                    }
                    continue;
                }

                var selectionsByRow = partGroup
                    .Select(row => new RowSelection
                    {
                        MaHang = (row["MaHang"]?.ToString() ?? string.Empty).Trim(),
                        Stt = SafeInt(row["STT"]),
                        LotText = row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                        SoLuong = SafeInt(row["SoLuong"]),
                        Selections = ParseLotSelections(
                            row["LotDaChon"]?.ToString(),
                            SafeInt(row["SoLuong"]))
                    })
                    .Where(x => x.Selections.Count > 0)
                    .OrderBy(x => x.Stt)
                    .ToList();

                Dictionary<string, int> allowedByLot;
                if (_fifoPerGear)
                {
                    // YMVN: mỗi Gear có ngân sách FIFO độc lập, tránh Gear 0 chặn Gear 4.
                    allowedByLot = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                    foreach (var gearQueue in fifo.GroupBy(x => GearOf(x.Key), StringComparer.OrdinalIgnoreCase))
                    {
                        string queueGear = gearQueue.Key;
                        int gearNeed = selectionsByRow.Sum(x => x.Selections
                            .Where(s => string.Equals(GearOf(s.LotKey), queueGear, StringComparison.OrdinalIgnoreCase))
                            .Sum(s => s.Quantity));
                        foreach (var item in BuildAllowedAllocation(gearQueue.ToList(), gearNeed))
                            allowedByLot[item.Key] = item.Value;
                    }
                }
                else
                {
                    int totalSelectedQty = selectionsByRow.Sum(x => x.Selections.Sum(s => s.Quantity));
                    allowedByLot = BuildAllowedAllocation(fifo, totalSelectedQty);
                }

                foreach (RowSelection row in selectionsByRow)
                {
                    var trial = new Dictionary<string, int>(
                        allowedByLot,
                        StringComparer.OrdinalIgnoreCase);

                    string requiredLot = string.Empty;
                    bool rowValid = true;

                    foreach (LotSelection selection in row.Selections)
                    {
                        int remaining;
                        if (!trial.TryGetValue(selection.LotKey, out remaining)
                            || remaining < selection.Quantity)
                        {
                            rowValid = false;
                            string selectionGear = GearOf(selection.LotKey);
                            requiredLot = FindRequiredLot(
                                _fifoPerGear
                                    ? fifo.Where(x => string.Equals(GearOf(x.Key), selectionGear, StringComparison.OrdinalIgnoreCase)).ToList()
                                    : fifo,
                                trial);
                            break;
                        }

                        trial[selection.LotKey] = remaining - selection.Quantity;
                    }

                    if (!rowValid)
                    {
                        result.Add(new FifoViolation
                        {
                            Stt = row.Stt,
                            MaHang = row.MaHang,
                            LotDaChon = row.LotText,
                            LotDungRaPhaiChon = requiredLot,
                            SlotIdDungRaPhaiChon = 0,
                            SoLuong = row.SoLuong
                        });
                        continue;
                    }

                    allowedByLot = trial;
                }
            }

            return result
                .GroupBy(x => new { x.Stt, x.MaHang, x.LotDaChon })
                .Select(g => g.First())
                .ToList();
        }

        private static string GearOf(string lotKey)
        {
            return PCTP.Common.LotContext.FromAmbient().GearOfKey(lotKey);
        }

        private static Dictionary<string, int> BuildAllowedAllocation(
            List<FifoStockLine> fifo,
            int requiredQty)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            int remaining = Math.Max(requiredQty, 0);

            foreach (FifoStockLine row in fifo)
            {
                if (remaining <= 0)
                    break;

                int allowed = Math.Min(remaining, row.Stock);
                if (allowed <= 0)
                    continue;

                result[row.Key] = allowed;
                remaining -= allowed;
            }

            return result;
        }

        private static string FindRequiredLot(
            List<FifoStockLine> fifo,
            Dictionary<string, int> remainingAllowed)
        {
            foreach (FifoStockLine row in fifo)
            {
                int remaining;
                if (remainingAllowed.TryGetValue(row.Key, out remaining)
                    && remaining > 0)
                    return row.Display;
            }

            return fifo.Count == 0 ? string.Empty : fifo[0].Display;
        }

        private static int SafeInt(object value)
        {
            if (value == null || value == DBNull.Value)
                return 0;

            int.TryParse(value.ToString(), out int result);
            return result;
        }

        private static List<LotSelection> ParseLotSelections(
            string value,
            int defaultQuantity)
        {
            var result = new List<LotSelection>();
            if (string.IsNullOrWhiteSpace(value))
                return result;

            foreach (string token in value.Split(
                new[] { ',' },
                StringSplitOptions.RemoveEmptyEntries))
            {
                string part = token.Trim();
                if (string.IsNullOrWhiteSpace(part))
                    continue;

                int separator = part.LastIndexOf('-');
                if (separator <= 0 || separator >= part.Length - 1)
                {
                    if (defaultQuantity <= 0)
                        continue;

                    string key = PCTP.Common.LotCodeHelper.GetSearchKey(part);

                    result.Add(new LotSelection
                    {
                        LotKey = key,
                        Lot = part,
                        Quantity = defaultQuantity
                    });
                    continue;
                }

                string lotPart = part.Substring(0, separator).Trim();
                string qtyPart = part.Substring(separator + 1).Trim();

                int quantity;
                if (!int.TryParse(qtyPart, out quantity) || quantity <= 0)
                {
                    if (defaultQuantity <= 0)
                        continue;

                    string key = PCTP.Common.LotCodeHelper.GetSearchKey(part);

                    result.Add(new LotSelection
                    {
                        LotKey = key,
                        Lot = part,
                        Quantity = defaultQuantity
                    });
                    continue;
                }

                string lotKey = PCTP.Common.LotCodeHelper.GetSearchKey(lotPart);

                result.Add(new LotSelection
                {
                    LotKey = lotKey,
                    Lot = lotPart,
                    Quantity = quantity
                });
            }

            return result;
        }

        private sealed class LotSelection
        {
            public string LotKey { get; set; }
            public string Lot { get; set; }
            public int Quantity { get; set; }
        }

        private sealed class RowSelection
        {
            public string MaHang { get; set; }
            public int Stt { get; set; }
            public string LotText { get; set; }
            public int SoLuong { get; set; }
            public List<LotSelection> Selections { get; set; }
        }

        private sealed class FifoStockLine
        {
            public string Key { get; set; }
            public string Display { get; set; }
            public int Stock { get; set; }
        }
    }
}
