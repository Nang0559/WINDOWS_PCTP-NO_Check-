using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    public sealed class PhieuValidationRepository : SqlRepositoryBase, IPhieuValidationRepository
    {
        private readonly ISiteContext _site;
        private readonly string _customerNo;

        protected override string AmbientSiteCode => _site.SiteCode;

        public PhieuValidationRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null, string customerNo = null) : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _customerNo = (customerNo ?? string.Empty).Trim();
        }

        /// <summary>
        /// Authoritative FIFO re-check immediately before CNK.
        /// Only FIFO-enabled parts are evaluated.
        /// This method is read-only: it never changes LOT/TMP/DOCQR data.
        /// </summary>
        public List<FifoViolation> CheckFifoViolations(string tmpTable)
        {
            Db.ValidateTableName(tmpTable);

            var result = new List<FifoViolation>();

            DataTable selectedRows = LoadData($@"
SELECT
    tmp.STT,
    tmp.MAHANG AS MaHang,
    tmp.LOT AS LotDaChon,
    ISNULL(tmp.SOLUONG, 0) AS SoLuong
FROM [{tmpTable}] tmp
WHERE ISNULL(tmp.STATUS, '') NOT IN ('NG', 'OK')
  AND ISNULL(tmp.LOT, '') <> ''
ORDER BY tmp.MAHANG, tmp.STT;");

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
                        AmbientSiteCode, r["LotDaChon"]?.ToString() ?? string.Empty);
                    bool allowed = !string.IsNullOrWhiteSpace(factoryPart)
                        && resolver.ResolveCandidates(AmbientSiteCode, _customerNo, customerPart)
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
            }

            foreach (var partGroup in resolvedRows
                .Where(x => x.IsAllowed && enforced.Contains(x.FactoryPartNo))
                .GroupBy(x => x.FactoryPartNo, x => x.Row, StringComparer.OrdinalIgnoreCase))
            {
                string maHang = partGroup.Key;
                if (string.IsNullOrEmpty(maHang)) continue;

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
                    new SqlParameter("@ma", maHang));

                var fifo = fifoRows.AsEnumerable()
                    .Select(r => new FifoStockLineInternal
                    {
                        Key = r["LOTKEY"]?.ToString()?.Trim() ?? string.Empty,
                        Display = r["LOTDISPLAY"]?.ToString()?.Trim() ?? string.Empty,
                        Stock = r["SLCONLAI"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLCONLAI"])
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
                            MaHang = maHang,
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

                int totalSelectedQty = selectionsByRow.Sum(x => x.Selections.Sum(s => s.Quantity));
                var allowedByLot = BuildAllowedAllocation(fifo, totalSelectedQty);

                foreach (RowSelection row in selectionsByRow)
                {
                    var trial = new Dictionary<string, int>(allowedByLot, StringComparer.OrdinalIgnoreCase);
                    string requiredLot = string.Empty;
                    bool rowValid = true;

                    foreach (LotSelection selection in row.Selections)
                    {
                        int remaining;
                        if (!trial.TryGetValue(selection.LotKey, out remaining) || remaining < selection.Quantity)
                        {
                            rowValid = false;
                            requiredLot = FindRequiredLot(fifo, trial);
                            break;
                        }

                        trial[selection.LotKey] = remaining - selection.Quantity;
                    }

                    if (!rowValid)
                    {
                        result.Add(new FifoViolation
                        {
                            Stt = row.Stt,
                            MaHang = maHang,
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

        private static Dictionary<string, int> BuildAllowedAllocation(
            List<FifoStockLineInternal> fifo,
            int requiredQty)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            int remaining = Math.Max(requiredQty, 0);

            foreach (FifoStockLineInternal row in fifo)
            {
                if (remaining <= 0) break;
                int allowed = Math.Min(remaining, row.Stock);
                if (allowed <= 0) continue;
                result[row.Key] = allowed;
                remaining -= allowed;
            }

            return result;
        }

        private static string FindRequiredLot(
            List<FifoStockLineInternal> fifo,
            Dictionary<string, int> remainingAllowed)
        {
            foreach (FifoStockLineInternal row in fifo)
            {
                int remaining;
                if (remainingAllowed.TryGetValue(row.Key, out remaining) && remaining > 0)
                    return row.Display;
            }

            return fifo.Count == 0 ? string.Empty : fifo[0].Display;
        }

        private static int SafeInt(object value)
        {
            if (value == null || value == DBNull.Value) return 0;
            int.TryParse(value.ToString(), out int result);
            return result;
        }

        private static List<LotSelection> ParseLotSelections(string value, int defaultQuantity)
        {
            var result = new List<LotSelection>();
            if (string.IsNullOrWhiteSpace(value)) return result;

            foreach (string token in value.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string part = token.Trim();
                if (string.IsNullOrWhiteSpace(part)) continue;

                int separator = part.LastIndexOf('-');

                // Single LOT: quantity comes from the delivery row.
                if (separator <= 0 || separator >= part.Length - 1)
                {
                    if (defaultQuantity <= 0) continue;
                    string lot = part;
                    string key = PCTP.Common.LotCodeHelper.GetSearchKey(lot);
                    result.Add(new LotSelection
                    {
                        LotKey = key,
                        Lot = lot,
                        Quantity = defaultQuantity
                    });
                    continue;
                }

                string lotPart = part.Substring(0, separator).Trim();
                string qtyPart = part.Substring(separator + 1).Trim();

                int quantity;
                if (!int.TryParse(qtyPart, out quantity) || quantity <= 0)
                {
                    // If suffix isn't numeric, treat the entire token as LOT.
                    if (defaultQuantity <= 0) continue;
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
            public int Stt { get; set; }
            public string LotText { get; set; }
            public int SoLuong { get; set; }
            public List<LotSelection> Selections { get; set; }
        }

        private sealed class FifoStockLineInternal
        {
            public string Key { get; set; }
            public string Display { get; set; }
            public int Stock { get; set; }
        }

        #region IPhieuValidationRepository

        public int CountDocQRCode(string docQRTable)
        {
            Db.ValidateTableName(docQRTable);
            object raw = Db.ExecuteScalar($"SELECT COUNT(*) FROM [{docQRTable}]");
            return DbValueHelper.SafeInt(raw);
        }

        /// <summary>
        /// Replaces the legacy scalar function dbo.ufn_QRcode_ADD_CMD_MANG(), which does not exist in FVN_PCTP (Msg 4121).
        /// Same rule, evaluated on the staging table of the active delivery stream and the canonical, Site-scoped QR stream:
        /// 1 = a line without LOT whose FCC part already has a QR row; 2 = every line has a LOT but one is not OK; 0 = otherwise.
        /// The Giao DB stream (staging table name ending in DB) reads dbo.FVN_DocQrCodeDb, every other stream dbo.FVN_DocQrCode.
        /// Table names are validated by <see cref="PhieuSqlExecutor.ValidateTableName"/>; the Site comes from the ambient Site context.
        /// </summary>
        public bool CheckCoMaNG(string tenBan)
        {
            Db.ValidateTableName(tenBan);
            string qrTable = tenBan.TrimEnd().EndsWith("DB", StringComparison.OrdinalIgnoreCase)
                ? "FVN_DocQrCodeDb" : "FVN_DocQrCode";
            DataTable dt = LoadData($@"
SELECT CASE
         WHEN EXISTS (SELECT 1 FROM [{tenBan}] t WITH (NOLOCK)
                      WHERE ISNULL(t.LOT, '') = ''
                        AND EXISTS (SELECT 1 FROM dbo.[{qrTable}] d WITH (NOLOCK)
                                    WHERE d.SiteCode = @site AND d.MAHANGHVN = t.MAHANG)) THEN 1
         WHEN NOT EXISTS (SELECT 1 FROM [{tenBan}] WITH (NOLOCK) WHERE ISNULL(LOT, '') = '')
          AND EXISTS (SELECT 1 FROM [{tenBan}] WITH (NOLOCK) WHERE ISNULL([STATUS], '') <> 'OK') THEN 2
         ELSE 0 END AS Gt;");
            int result = dt != null && dt.Rows.Count > 0 ? DbValueHelper.SafeInt(dt.Rows[0]["Gt"]) : 0;
            return result == 1 || result == 2;
        }

        /// <summary>Legacy signature retained for callers; now performs the same customer-scoped IFS/MES FCC validation.</summary>
        public bool KiemTraMaTrongPhieu(string factoryPartNo, string tenBan)
        {
            return KiemTraMaTrongPhieu(factoryPartNo, tenBan, _customerNo);
        }

        /// <summary>
        /// FCC label supplies the factory Inventory Part; the order grid MAHANG is the customer part.
        /// Accept only when at least one row in this customer's order resolves through IFS + MES variants to the scanned factory code.
        /// </summary>
        public bool KiemTraMaTrongPhieu(string factoryPartNo, string tenBan, string customerNo)
        {
            Db.ValidateTableName(tenBan);
            if (string.IsNullOrWhiteSpace(factoryPartNo) || string.IsNullOrWhiteSpace(customerNo) || string.IsNullOrWhiteSpace(AmbientSiteCode))
                return false;

            object raw = Db.ExecuteScalar(
                $"SELECT COUNT(*) FROM [{tenBan}] AS o WHERE EXISTS " +
                "(SELECT 1 FROM MES.fn_FVN_DeliveryPartCheck(@site, @customer, o.MAHANG, @factory) AS p WHERE p.CheckStatus = 'MATCH')",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = AmbientSiteCode },
                new SqlParameter("@customer", SqlDbType.NVarChar, 30) { Value = customerNo.Trim() },
                new SqlParameter("@factory", SqlDbType.NVarChar, 100) { Value = factoryPartNo.Trim() });
            return DbValueHelper.SafeInt(raw) > 0;
        }

        public DataTable GetDanhSachTrungMaSl(string maHang, int sl, PhieuTableSet tables)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return GetDanhSachTrungMaSl(maHang, sl, tables.TmpTable, tables.DocQRTable);
        }

        public DataTable GetDanhSachTrungMaSl(string maHang, int sl, string tenBan, string docQRTable)
        {
            Db.ValidateTableName(tenBan);
            Db.ValidateTableName(docQRTable);
            string sql = "SELECT STT, MAHANG, TENHANG, GIOGIAO, SOLUONG, " +
                         "CASE WHEN STATUS IS NULL OR STATUS = '' THEN N'Chưa Bắn QRCODE' " +
                         "WHEN STATUS = '0' THEN N'Đang Bắn QRCODE' " +
                         "WHEN STATUS = '1' THEN N'Đã Bắn QRCODE' ELSE STATUS END AS STATUS " +
                         $"FROM [{tenBan}] WHERE MAHANG = @ma AND SOLUONG = @sl " +
                         $"AND (LOT = '' OR LOT IS NULL) AND MAHANG IN (SELECT MAHANGFCC FROM [{docQRTable}] WHERE ISNULL(KETQUA,'') <> 'DG' GROUP BY MAHANGFCC)";
            return Db.LoadData(sql, new SqlParameter("@ma", maHang ?? ""), new SqlParameter("@sl", sl));
        }

        public int CountTrungMaSl(string maHang, int sl, PhieuTableSet tables)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return CountTrungMaSl(maHang, sl, tables.TmpTable, tables.DocQRTable);
        }

        public int CountTrungMaSl(string maHang, int sl, string tenBan, string docQRTable)
        {
            Db.ValidateTableName(tenBan);
            Db.ValidateTableName(docQRTable);
            object raw = Db.ExecuteScalar($"SELECT COUNT(*) FROM [{tenBan}] WHERE MAHANG = @ma AND SOLUONG = @sl AND (LOT = '' OR LOT IS NULL) AND MAHANG IN (SELECT MAHANGFCC FROM [{docQRTable}] WHERE KETQUA <> 'DG' GROUP BY MAHANGFCC)", new SqlParameter("@ma", maHang ?? ""), new SqlParameter("@sl", sl));
            return DbValueHelper.SafeInt(raw);
        }

        public DataTable GetDonHangChuaLot(PhieuTableSet tables)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return GetDonHangChuaLot(tables.TmpTable, tables.DocQRTable);
        }

        public DataTable GetDonHangChuaLot(string tenBan, string docQRTable)
        {
            Db.ValidateTableName(tenBan);
            Db.ValidateTableName(docQRTable);
            string sql = $"SELECT STT, MAHANG, LOT, SOLUONG FROM [{tenBan}] WHERE (LOT = '' OR LOT IS NULL) AND MAHANG IN (SELECT MAHANGFCC FROM [{docQRTable}] WHERE ISNULL(KETQUA,'') <> 'DG' GROUP BY MAHANGFCC) ORDER BY STT";
            return Db.LoadData(sql);
        }

        public Dictionary<string, int> GetQcDongGoiBatch(List<string> maHangList)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            if (maHangList == null || maHangList.Count == 0) return result;
            string inClause = string.Join(",", maHangList.Select(m => $"'{m.Replace("'", "''")}'"));
            DataTable dt = Db.LoadData($"SELECT Code, ISNULL(CAST(MinCloseQty AS INT), 0) AS QC FROM dbo.vFVN_PCTP_ItemCatalog WHERE Code IN ({inClause})");
            foreach (DataRow row in dt.Rows) result[row["Code"].ToString().Trim()] = Convert.ToInt32(row["QC"]);
            return result;
        }

        public DataTable TinhHangThieuTuDonHang(DataTable donHang, string customerNo)
        {
            if (string.IsNullOrWhiteSpace(customerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo cho Site; không thể tính tồn theo mapping khách hàng.");
            var result = new DataTable();
            result.Columns.Add("MH", typeof(string));
            result.Columns.Add("GIOGIAO", typeof(string));
            result.Columns.Add("SLGIAO", typeof(int));
            result.Columns.Add("SLTHIEU", typeof(int));
            if (donHang == null || donHang.Rows.Count == 0) return result;

            var rows = new List<(string MaHang, string GioGiao, int Sl)>();
            foreach (DataRow row in donHang.Rows)
            {
                string status = row.Table.Columns.Contains("STATUS") ? row["STATUS"]?.ToString().Trim() ?? "" : "";
                if (string.Equals(status, "OK", StringComparison.OrdinalIgnoreCase)) continue;
                string maHang = row["MAHANG"]?.ToString().Trim() ?? "";
                if (string.IsNullOrEmpty(maHang)) continue;
                string gioGiao = row.Table.Columns.Contains("GIOGIAO") ? row["GIOGIAO"]?.ToString().Trim() ?? "" : "";
                int sl = row.Table.Columns.Contains("SOLUONG") && row["SOLUONG"] != DBNull.Value ? Convert.ToInt32(row["SOLUONG"]) : 0;
                rows.Add((maHang, gioGiao, sl));
            }
            if (rows.Count == 0) return result;

            // MAHANG là mã KHÁCH. Resolve ra toàn bộ mã Inventory Part hợp lệ (IFS + MES variants).
            // Preview hàng thiếu cộng tồn khả dụng trong tập mã này, nhưng chỉ là ước tính cung ứng:
            // khi quét FCC, mã thực giao được chốt và posting/FIFO phải dùng đúng PartNo đó.
            string site = AmbientSiteCode;
            var resolver = new DeliveryStockPartResolver();
            Func<string, string> normalizeCustomerPart = value => (value ?? string.Empty).Trim()
                .Replace("-", string.Empty).Replace(" ", string.Empty).ToUpperInvariant();

            var candidatesByCustomerPart = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
            foreach (string customerPart in rows.Select(x => x.MaHang).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                string key = normalizeCustomerPart(customerPart);
                if (candidatesByCustomerPart.ContainsKey(key)) continue;
                var candidates = resolver.ResolveCandidates(site, customerNo, customerPart)
                    .Where(x => x.IsUsable)
                    .Select(x => x.StockPartNo)
                    .Where(x => !string.IsNullOrWhiteSpace(x))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();
                candidatesByCustomerPart[key] = candidates;
                if (candidates.Count == 0)
                {
                    var unresolved = resolver.Resolve(site, customerNo, customerPart);
                    System.Diagnostics.Trace.TraceWarning("TinhHangThieuTuDonHang: " + unresolved.Message);
                }
            }

            var allFactoryParts = candidatesByCustomerPart.Values.SelectMany(x => x)
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var stockOnHand = resolver.StockOnHand(site, allFactoryParts, false);
            // Simulated pool is global by factory PartNo, so two customer codes sharing one Inventory Part
            // cannot count the same stock twice. Candidate ordering is only preview allocation, never a saved variant choice.
            var stockRemaining = new Dictionary<string, int>(stockOnHand, StringComparer.OrdinalIgnoreCase);

            var grouped = rows.GroupBy(r => new
                {
                    CustomerKey = normalizeCustomerPart(r.MaHang),
                    r.GioGiao
                })
                .Select(g => new
                {
                    MaHang = g.First().MaHang,
                    g.Key.CustomerKey,
                    g.Key.GioGiao,
                    SlGiao = g.Sum(x => x.Sl)
                })
                .OrderBy(x => x.GioGiao, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.CustomerKey, StringComparer.OrdinalIgnoreCase)
                .ToList();

            foreach (var line in grouped)
            {
                List<string> parts;
                if (!candidatesByCustomerPart.TryGetValue(line.CustomerKey, out parts) || parts.Count == 0)
                {
                    result.Rows.Add(line.MaHang, line.GioGiao, line.SlGiao, line.SlGiao);
                    continue;
                }

                int available = parts.Sum(p => stockRemaining.TryGetValue(p, out int qty) ? Math.Max(qty, 0) : 0);
                int allocated = Math.Min(line.SlGiao, available);
                int remainingToAllocate = allocated;
                foreach (string partNo in parts.OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    if (remainingToAllocate <= 0) break;
                    int onHand;
                    if (!stockRemaining.TryGetValue(partNo, out onHand)) onHand = 0;
                    int take = Math.Min(Math.Max(onHand, 0), remainingToAllocate);
                    stockRemaining[partNo] = onHand - take;
                    remainingToAllocate -= take;
                }

                int shortage = line.SlGiao - allocated;
                if (shortage > 0)
                    result.Rows.Add(line.MaHang, line.GioGiao, line.SlGiao, shortage);
            }
            return result;
        }

        public DataTable SoSanhLechIFS(DataTable donHangBangRieng, DataTable ifsData)
        {
            var result = new DataTable();
            result.Columns.Add("MAHANG", typeof(string));
            result.Columns.Add("TENHANG", typeof(string));
            result.Columns.Add("SOLUONG", typeof(int));
            result.Columns.Add("NGUON_LECH", typeof(string));

            var maBangRieng = BuildMaMap(donHangBangRieng);
            var maIfs = BuildMaMap(ifsData);

            foreach (var kv in maBangRieng)
                if (!maIfs.ContainsKey(kv.Key))
                    result.Rows.Add(kv.Key, kv.Value.TenHang, kv.Value.SoLuong, "Chỉ có ở Bảng Riêng");

            foreach (var kv in maIfs)
                if (!maBangRieng.ContainsKey(kv.Key))
                    result.Rows.Add(kv.Key, kv.Value.TenHang, kv.Value.SoLuong, "Chỉ có ở IFS");

            return result;
        }

        private static Dictionary<string, (string TenHang, int SoLuong)> BuildMaMap(DataTable dt)
        {
            var map = new Dictionary<string, (string, int)>(StringComparer.OrdinalIgnoreCase);
            if (dt == null) return map;

            foreach (DataRow row in dt.Rows)
            {
                string ma = dt.Columns.Contains("MAHANG") ? row["MAHANG"]?.ToString().Trim() ?? "" : "";
                if (string.IsNullOrEmpty(ma) || map.ContainsKey(ma)) continue;

                string ten = dt.Columns.Contains("TENHANG") ? row["TENHANG"]?.ToString().Trim() ?? "" : "";
                int sl = dt.Columns.Contains("SOLUONG") && row["SOLUONG"] != DBNull.Value
                    ? Convert.ToInt32(row["SOLUONG"])
                    : 0;

                map[ma] = (ten, sl);
            }

            return map;
        }

        #endregion
    }
}