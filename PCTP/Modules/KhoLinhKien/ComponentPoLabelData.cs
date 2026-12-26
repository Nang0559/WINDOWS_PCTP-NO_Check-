using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Dữ liệu tem thùng linh kiện A4 (16 tem/trang): Date | Stt | Time, PartNo, PartName, Maker | Quantity, QR,
    /// Quantity / DeptName-INVOICE và LOT. Danh tính (PartNo, LOT, số lượng, QR) lấy từ CHÍNH snapshot trong QR v3 và phải khớp dòng SQL;
    /// PartName / Maker / ngày / giờ / Stt / dòng PO chỉ là chữ mô tả lấy từ dữ liệu PO (QR không mang các trường này, §4.1 không đổi).
    /// Thuần C# (không DevExpress) để kiểm thử được.
    /// </summary>
    public static class ComponentPoLabelData
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        /// <param name="source">Kết quả MES.usp_FVN_ComponentPO_LabelList (migration 387 + 388).</param>
        /// <param name="printedAt">Giờ hiện tại, dùng khi tem chưa có lần in nào.</param>
        public static DataTable PrepareSheet(DataTable source, DateTime printedAt)
        {
            if (source == null) throw new ArgumentNullException("source");
            if (!source.Columns.Contains("QrPayload")) throw new InvalidOperationException("Dữ liệu tem thiếu cột QrPayload.");

            DataTable t = source.Copy();
            foreach (string c in new[] { "DateText", "SeqText", "TimeText", "QtyText", "LotDisplayText", "LotListMultiline" })
                if (!t.Columns.Contains(c)) t.Columns.Add(c, typeof(string));
            foreach (string c in new[] { "PartDescription", "SupplierCode", "SupplierName", "LotNo", "LabelId", "SiteCode", "ContainerCode", "PurchaseOrderNo" })
                if (!t.Columns.Contains(c)) t.Columns.Add(c, typeof(string));
            if (!t.Columns.Contains("LineNo")) t.Columns.Add("LineNo", typeof(string));

            int index = 0;
            foreach (DataRow r in t.Rows)
            {
                index++;
                string qr = Str(r, "QrPayload");
                FvnLabelSnapshot s; string error = null; string referenceId;
                if (FvnLabelCodec.TryParseReference(qr, out referenceId)) s = HandlingUnitLabelData.FromReferenceRow(r, referenceId);
                else if (!FvnLabelCodec.TryDecode(qr, out s, out error))
                    throw new InvalidOperationException("Tem #" + index + " không phải QR FVN v3 hợp lệ: " + error);
                if (s.Contents == null || s.Contents.Count == 0)
                    throw new InvalidOperationException("Tem #" + index + " không có dòng LOT trong QR.");

                string rowLabelId = Str(r, "LabelId");
                if (rowLabelId.Length > 0 && !string.Equals(rowLabelId, s.LabelId, StringComparison.Ordinal))
                    throw new InvalidOperationException("Tem #" + index + ": ComponentLot.LabelId khác LabelId nhúng trong QR.");
                if (t.Columns.Contains("HandlingUnitLabelId"))
                {
                    string huLabelId = Str(r, "HandlingUnitLabelId");
                    if (!string.Equals(huLabelId, s.LabelId, StringComparison.Ordinal))
                        throw new InvalidOperationException("Tem #" + index + ": HandlingUnit.LabelId khác LabelId nhúng trong QR.");
                }

                // Chữ in phải khớp QR: lệch là lỗi, không in.
                string rowPart = Str(r, "PartNo");
                if (rowPart.Length > 0 && !string.Equals(rowPart, s.PartNo, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Tem #" + index + ": mã hàng trên dữ liệu (" + rowPart + ") khác QR (" + s.PartNo + "); không in.");
                decimal? total = s.TotalQuantity;
                if (total.HasValue && t.Columns.Contains("IssuedQty") && !r.IsNull("IssuedQty") && Convert.ToDecimal(r["IssuedQty"], Inv) != total.Value)
                    throw new InvalidOperationException("Tem #" + index + ": số lượng trên dữ liệu khác QR (" + total.Value.ToString("0.####", Inv) + "); không in.");
                string rowLot = Str(r, "LotNo");
                if (s.Contents.Count == 1 && rowLot.Length > 0 && !string.Equals(rowLot, s.Contents[0].LotNo, StringComparison.Ordinal))
                    throw new InvalidOperationException("Tem #" + index + ": LOT trên dữ liệu (" + rowLot + ") khác QR (" + s.Contents[0].LotNo + "); không in.");

                r["PartNo"] = s.PartNo;
                r["LabelId"] = s.LabelId;
                // LabelId stays in the QR/database contract. The printed identifier is the readable PO/HU pair.
                r["ContainerCode"] = Str(r, "ContainerCode").Length > 0
                    ? Str(r, "ContainerCode") : "TEM-" + Str(r, "PurchaseOrderNo") + "-" + Str(r, "TemNo");
                r["SiteCode"] = s.Site;
                r["SupplierCode"] = Str(r, "SupplierCode");
                r["SupplierName"] = Str(r, "SupplierName");
                r["PartDescription"] = Str(r, "PartDescription");
                r["LineNo"] = Str(r, "LineNo");
                r["SeqText"] = Str(r, "TemNo");
                r["DateText"] = !t.Columns.Contains("LotIssueDate") || r.IsNull("LotIssueDate") ? string.Empty : Convert.ToDateTime(r["LotIssueDate"], Inv).ToString("dd-MMM", Inv);
                r["TimeText"] = PrintHour(t, r, printedAt).ToString(Inv) + "h";

                if (s.Contents.Count == 1)
                {
                    r["LotNo"] = s.Contents[0].LotNo;
                    r["LotDisplayText"] = s.Contents[0].LotNo;
                    r["LotListMultiline"] = string.Empty;
                }
                else
                {
                    // HU nhiều LOT: không in một LOT đại diện (§5.1); liệt kê từng dòng LOT: SL.
                    r["LotNo"] = s.Contents[0].LotNo;
                    r["LotDisplayText"] = "NHIỀU LOT (" + s.Contents.Count + ")";
                    r["LotListMultiline"] = string.Join("\n", s.Contents.Select(c => c.LotNo + ": " + QtyText(c.Quantity) + " " + c.Uom));
                }
                r["QtyText"] = total.HasValue
                    ? QtyText(total.Value) + " " + s.Contents[0].Uom
                    : string.Join(" + ", s.Contents.Select(c => QtyText(c.Quantity) + " " + c.Uom));
            }
            return t;
        }

        /// <summary>Bảng in theo bố cục chuẩn FVN_CARTON: kiểm chữ khớp QR như <see cref="PrepareSheet"/>, giữ chữ mô tả PO ở MetaText.</summary>
        public static DataTable BuildStandard(DataTable source, DateTime printedAt)
        {
            DataTable sheet = PrepareSheet(source, printedAt);
            DataTable table = HandlingUnitLabelData.Prepare(sheet);
            if (table.Rows.Count != sheet.Rows.Count)
                throw new InvalidOperationException("Số dòng tem không khớp dữ liệu PO; không in.");

            for (int i = 0; i < table.Rows.Count; i++)
            {
                DataRow r = sheet.Rows[i];
                table.Rows[i][FvnLabelPrintTable.ColMetaText] = string.Join("\n",
                    "PartName: " + Str(r, "PartDescription"),
                    "Maker: " + (Str(r, "SupplierCode") + " " + Str(r, "SupplierName")).Trim(),
                    "Date: " + Str(r, "DateText") + " | Stt: " + Str(r, "SeqText") + " | Time: " + Str(r, "TimeText"),
                    Str(r, "PurchaseOrderNo") + " | " + Str(r, "ContainerCode"));
            }
            return table;
        }

        /// <summary>Giờ in đã ghi trong lịch sử (in lại ra đúng giờ cũ); chưa in thì giờ hiện tại.</summary>
        private static int PrintHour(DataTable t, DataRow r, DateTime printedAt)
        {
            if (t.Columns.Contains("PrintedAtUtc") && !r.IsNull("PrintedAtUtc"))
            {
                DateTime utc = DateTime.SpecifyKind(Convert.ToDateTime(r["PrintedAtUtc"], Inv), DateTimeKind.Utc);
                return utc.ToLocalTime().Hour;
            }
            return printedAt.Hour;
        }

        private static string Str(DataRow r, string column)
        {
            return r.Table.Columns.Contains(column) && !r.IsNull(column) ? Convert.ToString(r[column], Inv).Trim() : string.Empty;
        }

        private static string QtyText(decimal value) { return value.ToString("#,##0.###", Inv); }
    }
}
