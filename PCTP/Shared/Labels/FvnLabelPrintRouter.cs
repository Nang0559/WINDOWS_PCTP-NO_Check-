using System;
using System.Data;
using System.Globalization;

namespace PCTP.Shared.Labels
{
    /// <summary>Đường in của một lô tem thùng/pallet.</summary>
    public enum FvnPrintRoute
    {
        /// <summary>Mọi QR là FVN v3: in bằng <see cref="FvnLabelReport"/> từ snapshot trong QR.</summary>
        Fvn = 1,
        /// <summary>Không QR nào là FVN v3 (writer SQL chưa cutover): giữ mẫu in cũ. TẠM THỜI, xóa ở Patch D.</summary>
        Legacy = 2
    }

    /// <summary>
    /// Chọn đường in cho bảng tem do SQL trả về (UNIFIED_LABEL_STANDARD.md §5, §13 #22).
    /// Tem đã là QR v3 PHẢI in từ snapshot (chữ in = QR, từng dòng LOT/Qty/Uom). Không có fallback theo từng dòng:
    /// một lô trộn QR v3 và QR cũ bị từ chối để không in nhầm hai kiểu trên cùng một lượt.
    /// Thuần C# (không DevExpress) để kiểm thử được.
    /// </summary>
    public static class FvnLabelPrintRouter
    {
        public const string QrColumn = HandlingUnitLabelData.QrColumn;

        public static FvnPrintRoute Classify(DataTable labels)
        {
            if (labels == null || labels.Rows.Count == 0 || !labels.Columns.Contains(QrColumn)) return FvnPrintRoute.Legacy;

            int v3 = 0;
            foreach (DataRow row in labels.Rows)
            {
                string qr = row[QrColumn] == DBNull.Value ? string.Empty : Convert.ToString(row[QrColumn], CultureInfo.InvariantCulture).Trim();
                FvnLabelSnapshot snapshot; string error;
                if (FvnLabelCodec.TryDecode(qr, out snapshot, out error)) v3++;
            }

            if (v3 == 0) return FvnPrintRoute.Legacy;
            if (v3 == labels.Rows.Count) return FvnPrintRoute.Fvn;
            throw new InvalidOperationException("Lô tem trộn QR FVN v3 (" + v3 + ") và QR cũ (" + (labels.Rows.Count - v3)
                + "). Không in chung; in riêng từng loại hoặc phát hành lại tem cũ theo chuẩn FVN v3.");
        }

        /// <summary>Dựng bảng in từ chính các QR v3 (REPRINT giữ nguyên LabelId/payload). Ném lỗi nếu có QR không hợp lệ.</summary>
        public static DataTable BuildFvnTable(DataTable labels)
        {
            return HandlingUnitLabelData.Prepare(labels);
        }
    }
}
