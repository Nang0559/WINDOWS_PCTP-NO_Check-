using System;
using System.Collections.Generic;
using System.Data;
using System.Text.RegularExpressions;
using PCTP.Common;
using PCTP.Modules.GiaoHangKhach.Configuration;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// YMVN business validation: configured labels supply the resolved Gear field,
    /// and scanned rows persist that Gear for completion. Character 13 is retained
    /// only as a fallback for legacy rows that do not store Gear.
    /// </summary>
    internal static class YmvnGearQuantityValidator
    {
        private static readonly string[] PartColumns =
        {
            "MAHANGFCC", "MAHANG", "PART", "PARTNO", "PART NO", "ITEM", "ITEMNO", "CODE", "MÃ HÀNG"
        };

        private static readonly string[] GearColumns =
        {
            "GEAR", "Gear", "GEARCODE", "GEARNAME", "Gears"
        };

        private static readonly string[] QuantityColumns =
        {
            "SLTEMFCC", "SLTEM", "SLGIAO", "SOLUONG", "SỐ LƯỢNG", "SL", "QTY", "QUANTITY"
        };

        public static bool ValidateScan(
            string rawQr,
            DataTable orderRows,
            DataTable scannedRows,
            out string error,
            Func<int, string> gearNameByCode = null)
        {
            error = null;

            // Yamaha item card (PDF417: P..K..Q..) carries no LOT/Gear. Order No and part pairing
            // with the preceding FCC tem are checked by DocQRScanEngine.
            string temPart, temOrder;
            int temQty;
            if (YmvnTemParser.TryParse(rawQr, out temPart, out temOrder, out temQty))
                return true;

            string part;
            string gear;
            int quantity;
            if (!TryParseQr(rawQr, gearNameByCode, out part, out gear, out quantity, out error))
                return false;

            int required;
            if (!TryGetRequiredQuantity(orderRows, part, gear, out required, out error))
                return false;

            int alreadyScanned = SumScannedQuantity(scannedRows, part, gear, gearNameByCode);
            if (alreadyScanned + quantity > required)
            {
                error = string.Format(
                    "YMVN: Gear {0} của mã hàng [{1}] vượt số lượng giao.\r\n\r\n" +
                    "Đã bắn: {2}\r\nTem hiện tại: {3}\r\nĐược giao: {4}",
                    gear, part, alreadyScanned, quantity, required);
                return false;
            }

            return true;
        }

        public static bool ValidateScan(
            ParsedLabel label,
            DataTable orderRows,
            DataTable scannedRows,
            out string error,
            Func<int, string> gearNameByCode = null)
        {
            error = null;
            if (label == null)
            {
                error = "Không có ParsedLabel để kiểm tra Gear/số lượng.";
                return false;
            }
            if (!label.IsRole(LabelRole.Fcc))
                return true;

            string part = NormalizePart(label.Get(LabelKey.PartNo));
            string rawGear = label.Get(LabelKey.Gear);
            string gear;
            int gearCode;
            if (TryGetInt(rawGear, out gearCode) && gearCode >= 0 && gearCode <= 9)
            {
                if (gearCode == 0)
                    gear = "0";
                else
                {
                    string catalogGear = null;
                    try { catalogGear = gearNameByCode == null ? null : gearNameByCode(gearCode); }
                    catch { catalogGear = null; }
                    gear = NormalizeGear(catalogGear);
                    if (string.IsNullOrEmpty(gear))
                        gear = NormalizeGear(rawGear);
                }
            }
            else
                gear = NormalizeGear(rawGear);
            int quantity;
            if (string.IsNullOrEmpty(part))
            {
                error = "Tem FCC cấu hình thiếu PartNo để kiểm tra đơn.";
                return false;
            }
            if (string.IsNullOrEmpty(gear))
            {
                error = "Tem FCC cấu hình thiếu Gear (GearSource=FIELD hoặc LOT_CHAR).";
                return false;
            }
            if (!label.TryGetInt(LabelKey.Qty, out quantity) || quantity <= 0)
            {
                error = "Số lượng tem FCC cấu hình không hợp lệ.";
                return false;
            }

            int required;
            if (!TryGetRequiredQuantity(orderRows, part, gear, out required, out error))
                return false;

            int alreadyScanned = SumScannedQuantity(scannedRows, part, gear, gearNameByCode);
            if (alreadyScanned + quantity > required)
            {
                error = string.Format(
                    "YMVN: Gear {0} của mã hàng [{1}] vượt số lượng giao.\r\n\r\nĐã bắn: {2}\r\nTem hiện tại: {3}\r\nĐược giao: {4}",
                    gear, part, alreadyScanned, quantity, required);
                return false;
            }
            return true;
        }

        public static bool ValidateCompletion(
            DataTable orderRows,
            DataTable scannedRows,
            out string error,
            Func<int, string> gearNameByCode = null)
        {
            error = null;

            Dictionary<string, int> required = AggregateOrder(orderRows, out error);
            if (required == null)
                return false;

            Dictionary<string, int> actual = AggregateScanned(scannedRows, gearNameByCode);
            if (actual.Count == 0)
            {
                error = "Chưa đọc QR YMVN hợp lệ nào. Không có dòng nào để tổng hợp LOT.";
                return false;
            }

            // Hoàn thành một phần: chỉ xác thực các nhóm PART+GEAR thực sự đã đọc.
            // Dòng chưa đọc không phải lỗi và không được ngăn LOT của dòng khác được tổng hợp.
            foreach (KeyValuePair<string, int> pair in actual)
            {
                int requiredQty;
                if (!required.TryGetValue(pair.Key, out requiredQty))
                {
                    string[] key = pair.Key.Split('|');
                    error = string.Format(
                        "QR YMVN có Gear không tồn tại trong Order.\\r\\n\\r\\nMã hàng: [{0}]\\r\\nGear: {1}.",
                        key[0], key[1]);
                    return false;
                }

                if (pair.Value > requiredQty)
                {
                    string[] key = pair.Key.Split('|');
                    error = string.Format(
                        "Số lượng QR YMVN vượt số lượng giao.\\r\\n\\r\\nMã hàng: [{0}]\\r\\nGear: {1}\\r\\nĐã bắn: {2}\\r\\nĐược giao: {3}",
                        key[0], key[1], pair.Value, requiredQty);
                    return false;
                }
            }

            return true;
        }

        private static bool TryParseQr(
            string rawQr,
            Func<int, string> gearNameByCode,
            out string part,
            out string gear,
            out int quantity,
            out string error)
        {
            part = string.Empty;
            gear = string.Empty;
            quantity = 0;
            error = null;

            if (string.IsNullOrWhiteSpace(rawQr))
            {
                error = "QR YMVN rỗng.";
                return false;
            }

            // FCC tem = 4 parts (lot:part:date:qty). A customer tem with 6+ parts is still accepted.
            string[] parts = rawQr.Trim().Split(':');
            if (parts.Length < 4)
            {
                error = "Mã QR không đúng định dạng YMVN!";
                return false;
            }

            string lot = parts[0].Trim();
            part = parts[1].Trim();

            if (!int.TryParse(parts[3].Trim(), out quantity) || quantity <= 0)
            {
                error = "Số lượng TEM YMVN không hợp lệ!";
                return false;
            }

            string gearChar = LotContext.FromAmbient().GearOfKey(lot);
            if (string.IsNullOrEmpty(gearChar))
            {
                error = string.Format("LOT FCC [{0}] chưa đủ dữ liệu V1 để xác định Gear. LOT cũ cần được đối chiếu theo MaterialLot/LayoutId.", lot);
                return false;
            }

            gear = GearFromChar(gearChar[0], gearNameByCode);
            if (string.IsNullOrEmpty(gear))
            {
                error = string.Format("Gear của LOT [{0}] không hợp lệ. GearCode [{1}] không có trong danh mục Gear.",
                    lot, gearChar);
                return false;
            }

            if (parts.Length > 6 && !string.IsNullOrWhiteSpace(parts[6]))
            {
                string qrGear = NormalizeGear(parts[6]);
                if (!string.IsNullOrEmpty(qrGear) && !string.Equals(qrGear, gear, StringComparison.OrdinalIgnoreCase))
                {
                    error = string.Format(
                        "Gear QR không khớp Gear xác định từ ký tự thứ 13 của LOT. LOT={0}, QR Gear={1}, Gear={2}.",
                        lot, parts[6].Trim(), gear);
                    return false;
                }
            }

            return true;
        }

        private static bool TryGetRequiredQuantity(
            DataTable orderRows,
            string part,
            string gear,
            out int required,
            out string error)
        {
            required = 0;
            error = null;

            Dictionary<string, int> aggregate = AggregateOrder(orderRows, out error);
            if (aggregate == null)
                return false;

            string key = MakeKey(part, gear);
            if (!aggregate.TryGetValue(key, out required))
            {
                error = string.Format(
                    "Mã hàng [{0}] không có Gear [{1}] trong Order YMVN.",
                    part, gear);
                return false;
            }

            return true;
        }

        private static Dictionary<string, int> AggregateOrder(DataTable table, out string error)
        {
            error = null;
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

            if (table == null || table.Rows.Count == 0)
            {
                error = "Không có dữ liệu Order YMVN để kiểm tra Gear/số lượng.";
                return null;
            }

            string partColumn = FindColumn(table, PartColumns);
            string gearColumn = FindColumn(table, GearColumns);
            string quantityColumn = FindColumn(table, QuantityColumns);

            if (partColumn == null || gearColumn == null || quantityColumn == null)
            {
                error = string.Format(
                    "Không xác định được cột Order YMVN cho Gear/số lượng. Part=[{0}], Gear=[{1}], Quantity=[{2}].",
                    partColumn ?? "?", gearColumn ?? "?", quantityColumn ?? "?");
                return null;
            }

            foreach (DataRow row in table.Rows)
            {
                string part = NormalizePart(row[partColumn]);
                object rawGear = row[gearColumn];
                int quantity;

                if (string.IsNullOrEmpty(part))
                    continue;
                if (!TryGetInt(row[quantityColumn], out quantity) || quantity <= 0)
                    continue;

                // GEAR đơn: "D", "E", "Gear D" -> toàn bộ SOLUONG thuộc Gear đó.
                // GEAR ghép: "Gear E :400pcs, Gear D :100pcs" -> tách thành
                // hai nhóm PART+GEAR độc lập, không gán tổng 500 cho cả hai Gear.
                List<KeyValuePair<string, int>> gearBreakdown;
                if (TryParseGearBreakdown(rawGear, out gearBreakdown))
                {
                    int breakdownTotal = 0;
                    foreach (KeyValuePair<string, int> item in gearBreakdown)
                    {
                        if (item.Value <= 0)
                            continue;

                        AddQuantity(result, MakeKey(part, item.Key), item.Value);
                        breakdownTotal += item.Value;
                    }

                    if (breakdownTotal != quantity)
                    {
                        error = string.Format(
                            "Tổng số lượng GEAR ghép không khớp SOLUONG trong Order YMVN. Mã hàng [{0}], GEAR=[{1}], tổng chi tiết={2}, SOLUONG={3}.",
                            part, rawGear == null ? string.Empty : rawGear.ToString(),
                            breakdownTotal, quantity);
                        return null;
                    }

                    continue;
                }

                string rawGearText = rawGear == null || rawGear == DBNull.Value
                    ? string.Empty
                    : rawGear.ToString();
                if (rawGearText.IndexOf("GEAR", StringComparison.OrdinalIgnoreCase) >= 0 &&
                    (rawGearText.IndexOf(',') >= 0 ||
                     rawGearText.IndexOf(';') >= 0 ||
                     rawGearText.IndexOf(':') >= 0 ||
                     rawGearText.IndexOf("PCS", StringComparison.OrdinalIgnoreCase) >= 0))
                {
                    error = string.Format(
                        "Định dạng GEAR ghép không hợp lệ trong Order YMVN. Mã hàng [{0}], GEAR=[{1}].",
                        part, rawGearText);
                    return null;
                }

                // Phiếu giao có GEAR NULL/rỗng là Gear mặc định Code 0 trong B20Gear.
                // Dùng sentinel "0" nội bộ để vẫn phân biệt được nhóm Gear trống.
                string gear = rawGear == null || rawGear == DBNull.Value ||
                              string.IsNullOrWhiteSpace(rawGear.ToString())
                    ? "0"
                    : NormalizeGear(rawGear);

                if (string.IsNullOrEmpty(gear))
                    continue;

                AddQuantity(result, MakeKey(part, gear), quantity);
            }

            if (result.Count == 0)
            {
                error = "Order YMVN không có dòng Gear/số lượng hợp lệ.";
                return null;
            }

            return result;
        }

        private static Dictionary<string, int> AggregateScanned(DataTable table, Func<int, string> gearNameByCode)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            if (table == null) return result;

            string partColumn = FindColumn(table, PartColumns);
            string gearColumn = FindColumn(table, GearColumns);
            string lotColumn = FindColumn(table, "LOTFCC", "LotFCC", "LOTHVN", "LotHVN");
            string quantityColumn = FindColumn(table, "SLTEMFCC", "SlTemFCC", "SLTEM", "SlTemHVN");

            if (partColumn == null || quantityColumn == null || (gearColumn == null && lotColumn == null))
                return result;

            foreach (DataRow row in table.Rows)
            {
                string part = NormalizePart(row[partColumn]);
                string lot = lotColumn == null || row[lotColumn] == DBNull.Value ? string.Empty : row[lotColumn].ToString().Trim();
                int quantity;

                if (string.IsNullOrEmpty(part))
                    continue;
                if (!TryGetInt(row[quantityColumn], out quantity) || quantity <= 0)
                    continue;

                // Gear đã được resolve và lưu cùng dòng QR khi tem được scan theo profile.
                // Chỉ fallback sang Gear segment V1 qua LotCodeHelper cho dữ liệu legacy không có Gear lưu trữ.
                string gear = gearColumn == null || row[gearColumn] == DBNull.Value
                    ? string.Empty
                    : NormalizeGear(row[gearColumn]);
                if (string.IsNullOrEmpty(gear))
                    gear = GearFromLot(lot, gearNameByCode);
                if (string.IsNullOrEmpty(gear))
                    continue;

                string key = MakeKey(part, gear);
                int old;
                result.TryGetValue(key, out old);
                result[key] = old + quantity;
            }

            return result;
        }

        private static int SumScannedQuantity(DataTable table, string part, string gear, Func<int, string> gearNameByCode)
        {
            Dictionary<string, int> actual = AggregateScanned(table, gearNameByCode);
            int value;
            return actual.TryGetValue(MakeKey(part, gear), out value) ? value : 0;
        }

        private static string GearFromLot(string lot, Func<int, string> gearNameByCode)
        {
            string gearChar = LotContext.FromAmbient().GearOfKey(lot);
            if (string.IsNullOrEmpty(gearChar)) return string.Empty;
            return GearFromChar(gearChar[0], gearNameByCode);
        }

        /// <summary>
        /// Gear code char of the FCC LOT. The B20Gear catalog (via <paramref name="gearNameByCode"/>) is the
        /// source of truth; the built-in 1/2/3 table is only the fallback when no catalog is supplied.
        /// </summary>
        private static string GearFromChar(char code, Func<int, string> gearNameByCode)
        {
            // B20Gear.Code = 0 có Name rỗng theo thiết kế: đây là "không phân loại Gear",
            // không phải mã Gear thiếu trong danh mục.
            if (code == '0') return "0";

            if (gearNameByCode != null && code >= '0' && code <= '9')
            {
                string fromCatalog = null;
                try { fromCatalog = NormalizeGear(gearNameByCode(code - '0')); }
                catch { fromCatalog = null; }
                if (!string.IsNullOrEmpty(fromCatalog)) return fromCatalog;
            }

            switch (code)
            {
                case '1': return "A";
                case '2': return "B";
                case '3': return "D";
                default: return string.Empty;
            }
        }

        private static readonly Regex GearBreakdownPattern = new Regex(
            @"GEAR\s*([A-Z0-9])\s*[:：]\s*([0-9]+)\s*(?:PCS?|PIECES?)?",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static bool TryParseGearBreakdown(
            object rawValue,
            out List<KeyValuePair<string, int>> items)
        {
            items = new List<KeyValuePair<string, int>>();
            if (rawValue == null || rawValue == DBNull.Value)
                return false;

            string raw = rawValue.ToString();
            if (string.IsNullOrWhiteSpace(raw))
                return false;

            MatchCollection matches = GearBreakdownPattern.Matches(raw);
            if (matches.Count == 0)
                return false;

            // Không âm thầm bỏ sót một Gear token nếu chuỗi bị sai định dạng.
            int declaredGearCount = Regex.Matches(
                raw, @"GEAR\s*[A-Z0-9]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant).Count;
            if (declaredGearCount != matches.Count)
                return false;

            foreach (Match match in matches)
            {
                string gear = NormalizeGear(match.Groups[1].Value);
                int qty;
                if (string.IsNullOrEmpty(gear) ||
                    !int.TryParse(match.Groups[2].Value, out qty) ||
                    qty <= 0)
                {
                    items.Clear();
                    return false;
                }

                items.Add(new KeyValuePair<string, int>(gear, qty));
            }

            return items.Count > 0;
        }

        private static void AddQuantity(
            Dictionary<string, int> target,
            string key,
            int quantity)
        {
            int existing;
            target.TryGetValue(key, out existing);
            target[key] = checked(existing + quantity);
        }

        private static string NormalizeGear(object value)
        {
            if (value == null || value == DBNull.Value) return string.Empty;
            string raw = value.ToString().Trim().ToUpperInvariant();
            // Order text such as "GEAR D :200PCS" -> "D".
            Match gm = Regex.Match(raw, @"^GEAR\s*([A-Z0-9])(?![A-Z0-9])");
            if (gm.Success) raw = gm.Groups[1].Value;
            if (raw == "1" || raw == "A" || raw == "GEAR A") return "A";
            if (raw == "2" || raw == "B" || raw == "GEAR B") return "B";
            if (raw == "3" || raw == "D" || raw == "GEAR D") return "D";
            return raw.Replace("GEAR", string.Empty).Trim();
        }

        private static string NormalizePart(object value)
        {
            if (value == null || value == DBNull.Value) return string.Empty;
            return value.ToString().Trim().ToUpperInvariant().Replace(" ", string.Empty);
        }

        private static string MakeKey(string part, string gear)
        {
            return NormalizePart(part) + "|" + NormalizeGear(gear);
        }

        private static string FindColumn(DataTable table, params string[] candidates)
        {
            foreach (string candidate in candidates)
            {
                foreach (DataColumn column in table.Columns)
                {
                    if (string.Equals(column.ColumnName, candidate, StringComparison.OrdinalIgnoreCase))
                        return column.ColumnName;
                }
            }
            return null;
        }

        private static bool TryGetInt(object value, out int result)
        {
            result = 0;
            if (value == null || value == DBNull.Value) return false;
            return int.TryParse(value.ToString().Trim(), out result);
        }
    }

    /// <summary>
    /// Yamaha (YMVN) item-card barcode: PDF417, ISO/IEC 15434 envelope with MH10 data identifiers:
    /// [)&gt;RS06 GS 9K.. GS P&lt;part,14&gt; GS V&lt;supplier&gt; GS 3L&lt;user&gt; GS K&lt;order,5&gt; GS Q&lt;total ordered,6&gt; ...
    /// Scanners often drop the GS/RS separators, so a positional fallback (P+14, K+5, Q+6, as the legacy
    /// YMVNDOCQRCODE.TachQRYMVN did) is used when no separator survives.
    /// </summary>
    internal static class YmvnTemParser
    {
        private static readonly char[] Separators = { '\u001D', '\u001E', '\u0004', '\u241D', '\u241E', '\u2404' };

        public static bool TryParse(string raw, out string part, out string order, out int quantity)
        {
            part = string.Empty;
            order = string.Empty;
            quantity = 0;

            if (string.IsNullOrWhiteSpace(raw)) return false;
            string s = raw.Trim().ToUpperInvariant();

            // FCC tems / customer tems with ':' are handled elsewhere (and part names may contain P/K/Q).
            if (s.IndexOf(':') >= 0) return false;

            string[] fields = s.Split(Separators, StringSplitOptions.RemoveEmptyEntries);
            if (fields.Length > 1)
            {
                foreach (string field in fields)
                {
                    string f = field.Trim();
                    if (f.Length < 2) continue;
                    if (f[0] == 'P' && part.Length == 0) part = f.Substring(1).Trim();
                    else if (f[0] == 'K' && order.Length == 0 && IsDigits(f, 1)) order = f.Substring(1);
                    else if (f[0] == 'Q' && quantity == 0 && IsDigits(f, 1)) int.TryParse(f.Substring(1), out quantity);
                }
            }

            if (part.Length == 0 || order.Length == 0 || quantity <= 0)
            {
                part = string.Empty;
                order = string.Empty;
                quantity = 0;

                Match mp = Regex.Match(s, @"P([A-Z0-9]{14})");
                if (!mp.Success) return false;
                string rest = s.Substring(mp.Index + mp.Length);
                Match mk = Regex.Match(rest, @"K(\d{5})");
                if (!mk.Success) return false;
                rest = rest.Substring(mk.Index + mk.Length);
                Match mq = Regex.Match(rest, @"Q(\d{6})");
                if (!mq.Success) return false;

                part = mp.Groups[1].Value;
                order = mk.Groups[1].Value;
                int.TryParse(mq.Groups[1].Value, out quantity);
            }

            return part.Length >= 8 && order.Length > 0 && quantity > 0;
        }

        private static bool IsDigits(string value, int start)
        {
            if (value.Length <= start) return false;
            for (int i = start; i < value.Length; i++)
                if (value[i] < '0' || value[i] > '9') return false;
            return true;
        }
    }
}
