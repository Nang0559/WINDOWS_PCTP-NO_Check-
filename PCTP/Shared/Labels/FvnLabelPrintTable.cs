using System;
using System.Collections.Generic;
using System.Data;
using System.Text;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Cầu nối DUY NHẤT từ snapshot FVN v3 sang dữ liệu của report in tem (UNIFIED_LABEL_STANDARD.md §5, acceptance #22).
    /// Mọi chữ trên tem lấy từ <see cref="FvnLabelPrintModel"/> (dựng từ đúng snapshot đã mã hóa vào QR); report không tự ghép
    /// PartNo/LOT/Qty. Mỗi dòng bảng được kiểm <see cref="FvnLabelPrintModel.MatchesQr"/> trước khi giao cho máy in:
    /// lệch giữa chữ in và QR là lỗi, không in. Thuần C# (không DevExpress) để kiểm thử được.
    /// </summary>
    public static class FvnLabelPrintTable
    {
        public const string ColTitle = "Title";
        public const string ColLabelId = "LabelId";
        public const string ColPartNo = "PartNo";
        public const string ColSite = "Site";
        /// <summary>Mỗi LOT một dòng "LOT  Qty UOM", cách nhau bằng xuống dòng, đúng thứ tự contents[] trong QR.</summary>
        public const string ColLotLinesText = "LotLinesText";
        public const string ColShowTotal = "ShowTotal";
        public const string ColTotalText = "TotalText";
        public const string ColQrPayload = "QrPayload";
        public const string ColMetaText = "MetaText";

        public static DataTable Build(IEnumerable<FvnLabelSnapshot> snapshots)
        {
            if (snapshots == null) throw new ArgumentNullException("snapshots");
            DataTable table = CreateSchema();
            int index = 0;
            foreach (FvnLabelSnapshot s in snapshots)
            {
                index++;
                FvnLabelPrintModel model;
                try { model = FvnLabelPrintModel.FromSnapshot(s); }
                catch (ArgumentException ex) { throw new InvalidOperationException("Tem #" + index + " không đúng contract FVN v3: " + ex.Message, ex); }
                AddRow(table, model, index);
            }
            if (table.Rows.Count == 0) throw new ArgumentException("Không có tem để in.", "snapshots");
            return table;
        }

        public static DataTable Build(FvnLabelSnapshot snapshot)
        {
            return Build(new[] { snapshot });
        }

        /// <summary>Dựng từ chuỗi QR đã phát hành: giải mã bằng parser FVN duy nhất rồi in lại từ snapshot (REPRINT giữ nguyên payload).</summary>
        public static DataTable BuildFromQr(IEnumerable<string> qrTexts, IDictionary<string, FvnLabelSnapshot> references = null)
        {
            if (qrTexts == null) throw new ArgumentNullException("qrTexts");
            DataTable table = CreateSchema();
            int index = 0;
            foreach (string qr in qrTexts)
            {
                index++;
                FvnLabelSnapshot s; string error;
                if (references != null && references.TryGetValue(qr, out s)) error = null; // FVN3R: nội dung từ CSDL
                else if (!FvnLabelCodec.TryDecode(qr, out s, out error))
                    throw new InvalidOperationException("QR #" + index + " không phải tem FVN v3 hợp lệ: " + error);
                AddRow(table, FvnLabelPrintModel.FromSnapshot(s, qr.Trim()), index); // in lại giữ nguyên chuỗi QR
            }
            if (table.Rows.Count == 0) throw new ArgumentException("Không có tem để in.", "qrTexts");
            return table;
        }

        public static string JoinLotLines(IList<FvnLabelPrintLine> lines)
        {
            var sb = new StringBuilder();
            for (int i = 0; i < lines.Count; i++)
            {
                if (i > 0) sb.Append(Environment.NewLine);
                sb.Append(lines[i].LotNo).Append("  ").Append(lines[i].QuantityText);
            }
            return sb.ToString();
        }

        private static DataTable CreateSchema()
        {
            var t = new DataTable("FvnLabel");
            t.Columns.Add(ColTitle, typeof(string));
            t.Columns.Add(ColLabelId, typeof(string));
            t.Columns.Add(ColPartNo, typeof(string));
            t.Columns.Add(ColSite, typeof(string));
            t.Columns.Add(ColLotLinesText, typeof(string));
            t.Columns.Add(ColShowTotal, typeof(bool));
            t.Columns.Add(ColTotalText, typeof(string));
            t.Columns.Add(ColQrPayload, typeof(string));
            t.Columns.Add(ColMetaText, typeof(string));
            return t;
        }

        public static DataTable CreateStandardSchema()
        {
            return CreateSchema();
        }

        private static void AddRow(DataTable table, FvnLabelPrintModel model, int index)
        {
            string error;
            if (!model.MatchesQr(out error))
                throw new InvalidOperationException("Tem #" + index + ": chữ in không khớp QR (" + error + ").");
            DataRow row = table.NewRow();
            row[ColTitle] = model.Title;
            row[ColLabelId] = model.LabelId;
            row[ColPartNo] = model.PartNo;
            row[ColSite] = model.Site;
            row[ColLotLinesText] = JoinLotLines(model.Lines);
            row[ColShowTotal] = model.ShowTotal;
            row[ColTotalText] = model.TotalText ?? string.Empty;
            row[ColQrPayload] = model.QrText;
            row[ColMetaText] = string.Empty;
            table.Rows.Add(row);
        }
    }
}
