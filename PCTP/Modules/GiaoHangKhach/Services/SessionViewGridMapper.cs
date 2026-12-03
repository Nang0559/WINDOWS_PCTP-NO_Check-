using System;
using System.Data;
using Newtonsoft.Json.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Adapts the canonical MES session read model to the legacy HVN delivery
    /// grid contract. The mapping is display-only; it does not authorize legacy
    /// scanner, stock-posting or confirmation commands.
    /// </summary>
    public static class SessionViewGridMapper
    {
        public static DataTable Map(DataTable readModel)
        {
            if (readModel == null) throw new ArgumentNullException(nameof(readModel));
            Require(readModel, "DeliverySessionLineId", "CustomerPartNo", "RequiredQty", "AllocatedQty", "ShippedQty");

            var result = new DataTable("MESDeliverySessionView");
            Add(result, "STT", typeof(int));
            Add(result, "GIOGIAO", typeof(string));
            Add(result, "MAHANG", typeof(string));
            Add(result, "TENHANG", typeof(string));
            Add(result, "DVT", typeof(string));
            Add(result, "DV", typeof(string)); // the HVN grid column "Đơn Vị" binds to DV
            Add(result, "CUA", typeof(string));
            Add(result, "TRUYEN", typeof(string));
            Add(result, "GEAR", typeof(string));
            Add(result, "XE", typeof(string));
            Add(result, "HOP", typeof(string));
            Add(result, "SOLUONG", typeof(decimal));
            Add(result, "LOT", typeof(string));
            Add(result, "STATUS", typeof(string));
            Add(result, "STATUSDOC", typeof(string));
            Add(result, "CHON", typeof(bool));
            Add(result, "PO_NO", typeof(string));
            Add(result, "PO_ITEM", typeof(string));
            Add(result, "ORDER_SOURCE", typeof(string));
            Add(result, "QR_COUNT", typeof(int));
            Add(result, "QR_QTY", typeof(decimal));
            Add(result, "ALLOCATED_QTY", typeof(decimal));
            Add(result, "SHIPPED_QTY", typeof(decimal));
            Add(result, "SHORTAGE_QTY", typeof(decimal));
            Add(result, "LOCATION_NO", typeof(string));
            Add(result, "FACTORY_PART_NO", typeof(string));
            Add(result, "CATALOG_NO", typeof(string));
            Add(result, "SOURCE_LINE_KEY", typeof(string));
            Add(result, "LINE_STATUS", typeof(string));

            int ordinal = 0;
            foreach (DataRow source in readModel.Rows)
            {
                if (source.IsNull("DeliverySessionLineId"))
                    continue; // tolerate a legacy LEFT JOIN header-only row; it is not a real order line

                ordinal++;
                decimal required = Decimal(source, "RequiredQty");
                decimal allocated = Decimal(source, "AllocatedQty");
                decimal shipped = Decimal(source, "ShippedQty");
                decimal qrQty = Decimal(source, "ScannedQty");
                decimal shortage = Math.Max(0m, required - allocated);
                int qrCount = Integer(source, "QrCount");
                string lot = Text(source, "LotNo");
                string locations = Text(source, "LocationNo");
                string lineStatus = Text(source, "LineStatus");

                DataRow target = result.NewRow();
                target["STT"] = ordinal;
                target["GIOGIAO"] = Text(source, "DeliveryHour");
                target["MAHANG"] = Text(source, "CustomerPartNo");
                target["TENHANG"] = Text(source, "Description");
                string uom = Text(source, "Uom");
                JObject payload = ParsePayload(Text(source, "SourcePayload"));
                target["DVT"] = uom;
                target["DV"] = uom.Length > 0 ? uom : PayloadText(payload, "DV");
                target["CUA"] = PayloadText(payload, "CUA");
                target["TRUYEN"] = PayloadText(payload, "TRUYEN");
                target["GEAR"] = PayloadText(payload, "GEAR");
                target["XE"] = PayloadText(payload, "XE");
                target["HOP"] = PayloadText(payload, "HOP");
                target["SOLUONG"] = required;
                target["LOT"] = lot;
                target["STATUS"] = shortage <= 0m ? "OK" : "CHƯA ĐỦ LOT";
                target["STATUSDOC"] = qrCount > 0 ? "OK" : "CHƯA QUÉT QR";
                target["CHON"] = false;
                target["PO_NO"] = string.Empty; // session schema does not store the original PO number
                target["PO_ITEM"] = string.Empty; // SourceLineKey is a technical id, not a customer PO item
                target["ORDER_SOURCE"] = Text(source, "OrderSource");
                target["QR_COUNT"] = qrCount;
                target["QR_QTY"] = qrQty;
                target["ALLOCATED_QTY"] = allocated;
                target["SHIPPED_QTY"] = shipped;
                target["SHORTAGE_QTY"] = shortage;
                target["LOCATION_NO"] = locations;
                target["FACTORY_PART_NO"] = Text(source, "FactoryPartNo");
                target["CATALOG_NO"] = Text(source, "CatalogNo");
                target["SOURCE_LINE_KEY"] = Text(source, "SourceLineKey");
                target["LINE_STATUS"] = lineStatus;
                result.Rows.Add(target);
            }

            if (result.Rows.Count == 0)
                throw new InvalidOperationException("Delivery Session không có dòng đơn hợp lệ để hiển thị.");
            return result;
        }

        // SourcePayload is optional: sessions created before migration 170 / this mapper simply show blanks.
        private static JObject ParsePayload(string json)
        {
            if (string.IsNullOrWhiteSpace(json)) return null;
            try { return JObject.Parse(json); }
            catch (Newtonsoft.Json.JsonException) { return null; }
        }

        private static string PayloadText(JObject payload, string key)
        {
            if (payload == null) return string.Empty;
            foreach (JProperty property in payload.Properties())
            {
                if (!string.Equals(property.Name, key, StringComparison.OrdinalIgnoreCase)) continue;
                return property.Value == null || property.Value.Type == JTokenType.Null
                    ? string.Empty
                    : Convert.ToString(property.Value, System.Globalization.CultureInfo.InvariantCulture).Trim();
            }
            return string.Empty;
        }

        private static void Require(DataTable table, params string[] columns)
        {
            foreach (string column in columns)
                if (!table.Columns.Contains(column))
                    throw new InvalidOperationException("MES read model thiếu cột bắt buộc: " + column);
        }

        private static void Add(DataTable table, string name, Type type)
        {
            table.Columns.Add(name, type);
        }

        private static string Text(DataRow row, string column)
        {
            if (!row.Table.Columns.Contains(column) || row.IsNull(column))
                return string.Empty;
            return Convert.ToString(row[column]).Trim();
        }

        private static decimal Decimal(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToDecimal(row[column])
                : 0m;
        }

        private static int Integer(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToInt32(row[column])
                : 0;
        }
    }
}
