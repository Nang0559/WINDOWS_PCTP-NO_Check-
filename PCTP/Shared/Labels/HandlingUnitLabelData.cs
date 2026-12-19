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
            foreach (DataRow row in raw.Rows)
                qrTexts.Add(row[QrColumn] == DBNull.Value ? string.Empty : Convert.ToString(row[QrColumn], CultureInfo.InvariantCulture).Trim());
            return FvnLabelPrintTable.BuildFromQr(qrTexts);
        }
    }
}
