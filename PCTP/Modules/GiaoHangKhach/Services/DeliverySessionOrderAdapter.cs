using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Repositories;
using System;
using System.Data;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Converts an already-loaded customer order DataTable into the durable session
    /// read model. It is deliberately independent of TMP/DOCQR table names.
    /// Customer/catalog/factory code resolution must be supplied by the single
    /// approved code-mapping layer; this adapter never guesses code equivalence.
    /// </summary>
    public sealed class DeliverySessionOrderAdapter
    {
        private readonly DeliverySessionReadModelRepository _repository;

        public DeliverySessionOrderAdapter(DeliverySessionReadModelRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public DeliverySessionContext CreateSessionFromOrders(
            DataTable sourceOrders,
            string siteCode,
            string customerNo,
            string deliveryMode,
            string orderSource,
            DateTime sessionDate,
            string deliveryHour,
            string actor,
            Func<DataRow, DeliverySessionPartMapping> resolvePart)
        {
            if (sourceOrders == null) throw new ArgumentNullException(nameof(sourceOrders));
            if (resolvePart == null) throw new ArgumentNullException(nameof(resolvePart));
            if (sourceOrders.Rows.Count == 0)
                throw new InvalidOperationException("Không tạo phiên giao hàng từ đơn rỗng.");

            var lines = DeliverySessionReadModelRepository.CreateLinePayload();
            int ordinal = 0;
            foreach (DataRow row in sourceOrders.Rows)
            {
                ordinal++;
                var mapped = resolvePart(row);
                if (mapped == null || string.IsNullOrWhiteSpace(mapped.CustomerPartNo)
                    || string.IsNullOrWhiteSpace(mapped.FactoryPartNo))
                    throw new InvalidOperationException("Không phân giải được CustomerPartNo → CatalogNo → FactoryPartNo tại dòng " + ordinal + ".");

                decimal qty = ReadDecimal(row, "SOLUONG");
                if (qty <= 0)
                    throw new InvalidOperationException("Số lượng đơn phải lớn hơn 0 tại dòng " + ordinal + ".");

                string customerPartNo = mapped.CustomerPartNo.Trim();
                string factoryPartNo = mapped.FactoryPartNo.Trim();
                string catalogNo = mapped.CatalogNo == null ? null : mapped.CatalogNo.Trim();
                string description = mapped.Description ?? ReadText(row, "TENHANG");
                string uom = mapped.Uom ?? ReadText(row, "DVT");
                if (customerPartNo.Length > 100 || factoryPartNo.Length > 100
                    || (catalogNo != null && catalogNo.Length > 100)
                    || (description != null && description.Length > 300)
                    || (uom != null && uom.Length > 20))
                    throw new InvalidOperationException("Mã hàng/mô tả/đơn vị vượt độ dài read model tại dòng " + ordinal + ".");

                DataRow line = lines.NewRow();
                line["SourceLineKey"] = BuildSourceLineKey(row, ordinal, customerPartNo, qty);
                line["CustomerPartNo"] = customerPartNo;
                line["CatalogNo"] = DbValue(catalogNo);
                line["FactoryPartNo"] = factoryPartNo;
                line["Description"] = DbValue(description);
                line["Uom"] = DbValue(uom);
                line["RequiredQty"] = qty;
                DateTime due;
                line["DueAt"] = DateTime.TryParse(ReadText(row, "NGAYGIAO"), CultureInfo.CurrentCulture,
                    DateTimeStyles.None, out due) ? (object)due : DBNull.Value;
                line["SourcePayload"] = SerializeOrderReferencePayload(row);
                lines.Rows.Add(line);
            }

            return _repository.CreateSessionWithLines(siteCode, customerNo, deliveryMode,
                orderSource, sessionDate, deliveryHour, actor, lines);
        }

        /// <summary>Legacy grid columns preserved in SourcePayload for the session View grid.</summary>
        public static readonly string[] DisplayPayloadColumns = { "CUA", "TRUYEN", "XE", "HOP", "GEAR", "DV" };

        private static object SerializeOrderReferencePayload(DataRow row)
        {
            if (row == null || row.Table == null) return DBNull.Value;
            var payload = new JObject();
            foreach (DataColumn column in row.Table.Columns)
            {
                string normalized = (column.ColumnName ?? string.Empty).Replace("_", string.Empty)
                    .Replace("-", string.Empty).Trim().ToUpperInvariant();
                bool isOrderRef = normalized.Contains("PO") || normalized.Contains("ORDER")
                    || normalized.Contains("DONHANG") || normalized.Contains("SOPHIEU");
                // Display-only columns of the legacy delivery grid (Cửa/Truyền/Xe/Hộp/Gear/ĐV).
                // The session line table has no dedicated columns for them, so they travel in
                // SourcePayload and SessionViewGridMapper reads them back for the View grid.
                // None of these keys is a PO/order key, so migration 162 PO_PART matching ignores them.
                bool isDisplayField = Array.IndexOf(DisplayPayloadColumns, normalized) >= 0;
                if (!(isOrderRef || isDisplayField))
                    continue;
                object value = row[column];
                if (value == null || value == DBNull.Value) continue;
                try { payload[column.ColumnName] = JToken.FromObject(value); }
                catch { payload[column.ColumnName] = Convert.ToString(value, CultureInfo.InvariantCulture); }
            }
            return payload.Properties().Any() ? payload.ToString(Formatting.None) : (object)DBNull.Value;
        }

        private static object DbValue(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim();
        }

        private static string ReadText(DataRow row, string column)
        {
            if (row == null || !row.Table.Columns.Contains(column) || row[column] == DBNull.Value)
                return string.Empty;
            return Convert.ToString(row[column], CultureInfo.InvariantCulture).Trim();
        }

        private static decimal ReadDecimal(DataRow row, string column)
        {
            string value = ReadText(row, column);
            decimal result;
            if (decimal.TryParse(value, NumberStyles.Any, CultureInfo.InvariantCulture, out result))
                return result;
            if (decimal.TryParse(value, NumberStyles.Any, CultureInfo.CurrentCulture, out result))
                return result;
            throw new InvalidOperationException("Không đọc được số lượng ở cột " + column + ".");
        }

        private static string BuildSourceLineKey(DataRow row, int ordinal, string customerPartNo, decimal qty)
        {
            string raw = ordinal.ToString(CultureInfo.InvariantCulture) + "|" + customerPartNo + "|"
                + ReadText(row, "CUA") + "|" + ReadText(row, "TRUYEN") + "|"
                + qty.ToString(CultureInfo.InvariantCulture) + "|" + ReadText(row, "GIOGIAO");
            byte[] bytes = Encoding.UTF8.GetBytes(raw);
            using (var sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(bytes);
                var sb = new StringBuilder(16);
                for (int i = 0; i < 8; i++) sb.Append(hash[i].ToString("x2", CultureInfo.InvariantCulture));
                return "SRC:" + ordinal.ToString("D6", CultureInfo.InvariantCulture) + ":" + sb;
            }
        }
    }

    /// <summary>Canonical code mapping result; mapping logic is injected, not duplicated.</summary>
    public sealed class DeliverySessionPartMapping
    {
        public string CustomerPartNo { get; set; }
        public string CatalogNo { get; set; }
        public string FactoryPartNo { get; set; }
        public string Description { get; set; }
        public string Uom { get; set; }
    }
}
