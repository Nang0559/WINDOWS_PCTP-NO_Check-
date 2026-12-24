using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Chuẩn bị dữ liệu in cho tem thùng HU thành phẩm (FG_HU_CARTON) theo UNIFIED_LABEL_STANDARD.md §5.1.
    /// Chỉ đọc cột <c>QrPayload</c> của bảng thô, giải mã bằng parser FVN v3 duy nhất rồi dựng bảng in qua
    /// <see cref="FvnLabelPrintTable"/>; mọi chữ trên tem (PartNo, từng LOT/Qty/Uom, TOTAL, Site, LabelId) lấy từ snapshot trong QR
    /// nên không thể lệch QR (§13 #22). QR không phải FVN v3 bị từ chối, không fallback (§13 #19).
    /// Thuần C# (không DevExpress) để kiểm thử được.
    /// </summary>
    public static class HandlingUnitLabelData
    {
        public const string QrColumn = "QrPayload";

        public static DataTable Prepare(DataTable raw)
        {
            if (raw == null) throw new ArgumentNullException("raw");
            if (!raw.Columns.Contains(QrColumn))
                throw new InvalidOperationException("Dữ liệu tem thùng HU thiếu cột '" + QrColumn + "'.");

            var qrTexts = new List<string>(raw.Rows.Count);
            var references = new Dictionary<string, FvnLabelSnapshot>(StringComparer.Ordinal);
            foreach (DataRow row in raw.Rows)
            {
                string qr = Text(row, QrColumn);
                string labelId;
                if (FvnLabelCodec.TryParseReference(qr, out labelId)) references[qr] = FromReferenceRow(row, labelId);
                qrTexts.Add(qr);
            }
            return FvnLabelPrintTable.BuildFromQr(qrTexts, references);
        }

        /// <summary>QR tham chiếu: danh tính lấy từ dữ liệu DB (cột ContentLines, mỗi dòng "LOT\tSL\tUOM").</summary>
        public static FvnLabelSnapshot FromReferenceRow(DataRow r, string labelId)
        {
            if (!string.Equals(Text(r, "LabelId"), labelId, StringComparison.Ordinal))
                throw new InvalidOperationException("LabelId của HU khác LabelId trong QR tham chiếu; không in.");
            string parsedId, category;
            if (!FvnLabelCodec.TryParseReference(Text(r, QrColumn), out parsedId, out category))
                throw new InvalidOperationException("Dòng tem tham chiếu thiếu QrPayload hợp lệ.");
            var s = new FvnLabelSnapshot
            {
                LabelId = labelId, LabelCategory = category, LabelType = FvnLabelCodec.TypeCarton, UseReference = true,
                PartNo = Text(r, "PartNo"), Site = Text(r, "SiteCode")
            };
            foreach (string line in Text(r, "ContentLines").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string[] f = line.Split('\t');
                s.Contents.Add(new FvnLabelContent(f[0], decimal.Parse(f[1], CultureInfo.InvariantCulture), f.Length > 2 ? f[2] : string.Empty));
            }
            string error;
            if (!FvnLabelCodec.TryValidate(s, out error))
                throw new InvalidOperationException("Dữ liệu HU của QR tham chiếu không hợp lệ: " + error);
            return s;
        }

        private static string Text(DataRow r, string column)
        {
            return r.Table.Columns.Contains(column) && !r.IsNull(column)
                ? Convert.ToString(r[column], CultureInfo.InvariantCulture).Trim() : string.Empty;
        }
    }
}
