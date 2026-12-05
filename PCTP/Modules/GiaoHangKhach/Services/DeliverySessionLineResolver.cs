using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Màn hình đọc QR cũ không có bước "chọn dòng đơn". Khi scan theo session, dòng đơn được suy ra từ cặp tem:
    /// mã FCC trên tem FCC + mã khách trên tem khách + số lượng còn lại của dòng.
    /// Không phụ thuộc SQL/UI nên test độc lập được; SQL vẫn là nơi kiểm tra cuối cùng (số dư, FIFO, trùng tem).
    /// </summary>
    public static class DeliverySessionLineResolver
    {
        public static string NormalizePart(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;
            return value.Replace(" ", string.Empty).Replace("\t", string.Empty)
                .Replace("\r", string.Empty).Replace("\n", string.Empty).Replace("\u00A0", string.Empty)
                .ToUpperInvariant();
        }

        /// <summary>Chuẩn hóa mã khách giống MES.fn_FVN_DeliveryPartCheck: bỏ khoảng trắng, dấu '-' và không phân biệt hoa thường.</summary>
        public static string NormalizeCustomerCode(string value)
        {
            return NormalizePart(value).Replace("-", string.Empty);
        }

        /// <summary>
        /// Mã trên tem khách có thuộc dòng đơn không, theo 3 tầng mã (mã khách → mã bán → mã sản xuất):
        /// (1) trùng mã khách của dòng; (2) tem mang chính mã sản xuất; (3) IFS Cross Reference dịch mã khách trên tem
        /// qua Sales Part ra đúng mã sản xuất của dòng (<paramref name="mapsToFactoryPart"/>(mã trên tem, mã sản xuất)).
        /// </summary>
        public static bool IsCustomerCodeOfLine(DataTable lines, DataRow row, string labelCode,
            Func<string, string, bool> mapsToFactoryPart)
        {
            string code = NormalizeCustomerCode(labelCode);
            if (code.Length == 0) return false;
            if (lines.Columns.Contains("CustomerPartNo")
                && string.Equals(NormalizeCustomerCode(Text(lines, row, "CustomerPartNo")), code, StringComparison.Ordinal))
                return true;
            if (MatchesAny(lines, row, NormalizePart(labelCode), "FactoryPartNo", "PartNo"))
                return true;
            if (mapsToFactoryPart == null) return false;
            string factory = Text(lines, row, "FactoryPartNo");
            if (factory.Trim().Length == 0) factory = Text(lines, row, "PartNo");
            return factory.Trim().Length > 0 && mapsToFactoryPart(NormalizePart(labelCode), factory.Trim());
        }

        /// <summary>
        /// Chọn dòng đầu tiên (theo hạn giao, giờ giao, id dòng) còn số lượng, khớp mã FCC và mã khách.
        /// customerPartNo rỗng (tem khách là QR Handling Unit FVN-HU) thì bỏ qua điều kiện mã khách.
        /// </summary>
        public static bool TryPick(DataTable lines, string fccPartNo, string customerPartNo, decimal? quantity,
            out long lineId, out string error, Func<string, string, bool> mapsToFactoryPart = null)
        {
            lineId = 0;
            error = null;
            if (lines == null || lines.Rows.Count == 0 || !lines.Columns.Contains("DeliverySessionLineId"))
            {
                error = "Session chưa có dòng đơn hàng nào để phân bổ.";
                return false;
            }

            string fcc = NormalizePart(fccPartNo);
            string customer = NormalizePart(customerPartNo);
            int fccMatches = 0, customerMatches = 0;
            var candidates = new List<DataRow>();
            var lineCodes = new List<string>();
            var mapped = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            Func<string, string, bool> cachedMap = null;
            if (mapsToFactoryPart != null)
                cachedMap = (code, factory) =>
                {
                    bool hit;
                    if (!mapped.TryGetValue(factory, out hit)) mapped[factory] = hit = mapsToFactoryPart(code, factory);
                    return hit;
                };

            foreach (DataRow row in lines.Rows)
            {
                if (row.IsNull("DeliverySessionLineId")) continue;
                if (!IsActiveLine(lines, row)) continue;
                if (!MatchesAny(lines, row, fcc, "FactoryPartNo", "PartNo")) continue;
                fccMatches++;
                if (customer.Length > 0 && !IsCustomerCodeOfLine(lines, row, customer, cachedMap))
                {
                    string codes = "mã khách [" + Text(lines, row, "CustomerPartNo") + "], mã bán [" + Text(lines, row, "CatalogNo") + "]";
                    if (!lineCodes.Contains(codes)) lineCodes.Add(codes);
                    continue;
                }
                customerMatches++;
                decimal remaining;
                if (TryRemaining(lines, row, out remaining))
                {
                    if (remaining <= 0) continue;
                    if (quantity.HasValue && quantity.Value > remaining) continue;
                }
                candidates.Add(row);
            }

            if (candidates.Count == 0)
            {
                if (fccMatches == 0)
                    error = "Mã FCC trên tem [" + fcc + "] không có dòng đơn nào trong session.";
                else if (customerMatches == 0)
                    error = "Mã khách trên tem [" + customer + "] không khớp dòng đơn nào có mã FCC [" + fcc + "]."
                        + "\nDòng đơn của mã sản xuất này: " + string.Join("; ", lineCodes.ToArray()) + ".";
                else
                    error = "Các dòng đơn của mã [" + fcc + "] đã đủ hoặc không còn đủ số lượng cho tem này"
                        + (quantity.HasValue ? " (SL tem " + quantity.Value.ToString(CultureInfo.InvariantCulture) + ")." : ".");
                return false;
            }

            candidates.Sort((a, b) => Compare(lines, a, b));
            lineId = Convert.ToInt64(candidates[0]["DeliverySessionLineId"], CultureInfo.InvariantCulture);
            return true;
        }

        private static bool IsActiveLine(DataTable lines, DataRow row)
        {
            if (!lines.Columns.Contains("LineStatus") || row.IsNull("LineStatus")) return true;
            string status = Convert.ToString(row["LineStatus"], CultureInfo.InvariantCulture).Trim().ToUpperInvariant();
            return status == "OPEN" || status == "ALLOCATED" || status == "PARTIAL";
        }

        private static bool MatchesAny(DataTable lines, DataRow row, string expected, params string[] columns)
        {
            if (expected.Length == 0) return false;
            foreach (string column in columns)
            {
                if (!lines.Columns.Contains(column) || row.IsNull(column)) continue;
                if (string.Equals(NormalizePart(Convert.ToString(row[column], CultureInfo.InvariantCulture)), expected, StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }

        private static bool TryRemaining(DataTable lines, DataRow row, out decimal remaining)
        {
            remaining = 0;
            if (!lines.Columns.Contains("RequiredQty") || row.IsNull("RequiredQty")) return false;
            remaining = Convert.ToDecimal(row["RequiredQty"], CultureInfo.InvariantCulture);
            if (lines.Columns.Contains("AllocatedQty") && !row.IsNull("AllocatedQty"))
                remaining -= Convert.ToDecimal(row["AllocatedQty"], CultureInfo.InvariantCulture);
            if (lines.Columns.Contains("ShippedQty") && !row.IsNull("ShippedQty"))
                remaining -= Convert.ToDecimal(row["ShippedQty"], CultureInfo.InvariantCulture);
            return true;
        }

        private static int Compare(DataTable lines, DataRow a, DataRow b)
        {
            int c = CompareDate(lines, a, b);
            if (c != 0) return c;
            c = string.CompareOrdinal(Text(lines, a, "DeliveryHour"), Text(lines, b, "DeliveryHour"));
            if (c != 0) return c;
            return Convert.ToInt64(a["DeliverySessionLineId"], CultureInfo.InvariantCulture)
                .CompareTo(Convert.ToInt64(b["DeliverySessionLineId"], CultureInfo.InvariantCulture));
        }

        private static int CompareDate(DataTable lines, DataRow a, DataRow b)
        {
            if (!lines.Columns.Contains("DueAt")) return 0;
            bool an = a.IsNull("DueAt"), bn = b.IsNull("DueAt");
            if (an && bn) return 0;
            if (an) return 1;          // dòng không có hạn giao xếp sau
            if (bn) return -1;
            return Convert.ToDateTime(a["DueAt"], CultureInfo.InvariantCulture)
                .CompareTo(Convert.ToDateTime(b["DueAt"], CultureInfo.InvariantCulture));
        }

        private static string Text(DataTable lines, DataRow row, string column)
        {
            return lines.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToString(row[column], CultureInfo.InvariantCulture) : string.Empty;
        }
    }
}
