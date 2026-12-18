using System;
using PCTP.Shared;

namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    /// <summary>
    /// QR tem linh kiện (mô hình LOT tập trung): tiền tố chuẩn và alias cũ được khai báo duy nhất trong QrKindRegistry.
    /// Alias cũ có thể không mang số tem (TemNo = 0); LOT cũ giữ nguyên, không cắt theo tiền tố LOT mới.
    /// Không dùng tiền tố FVN2: FVN2| đã là QR palet (FVN2|PalletNo) và tem công đoạn (FVN2|LabelCode|LOT|OperationNo).
    /// Chỉ so khớp CHÍNH XÁC: LotNo cũ bắt đầu bằng 16 ký tự của LotNo mới nên không bao giờ được cắt/so khớp theo tiền tố.
    /// </summary>
    public static class ComponentLabelQr
    {
        /// <summary>Tiền tố cũ, vẫn đọc được. Tiền tố sinh ra do <see cref="QrKindRegistry.EmitPrefix"/> quyết định.</summary>
        public static string Prefix { get { var prefixes = QrKindRegistry.AcceptedPrefixes(QrKind.Component); return prefixes[prefixes.Length - 1]; } }
        public const int MaxLotLength = 120;

        /// <param name="requirePrefix">true: bắt buộc tiền tố linh kiện đã đăng ký. false: chấp nhận thêm LOT trần (tem in tay, xuất linh kiện).</param>
        /// <param name="temNo">0 khi QR không mang số tem (tem cũ hoặc LOT trần).</param>
        public static bool TryParse(string raw, bool requirePrefix, out string lotNo, out int temNo, out string error)
        {
            lotNo = string.Empty; temNo = 0; error = null;
            string text = (raw ?? string.Empty).Trim();
            QrKind kind = QrKindRegistry.Classify(text);
            bool hasPrefix = kind == QrKind.Component;
            if (requirePrefix && !hasPrefix)
            {
                error = "QR linh kiện không hợp lệ. Tem phải có định dạng " + QrKindRegistry.FormatHint(QrKind.Component) + ".";
                return false;
            }

            string lot;
            int tem;
            if (hasPrefix)
            {
                if (!QrKindRegistry.TryParseTem(text, out kind, out lot, out tem))
                {
                    error = "QR linh kiện không hợp lệ. Định dạng được chấp nhận: " + QrKindRegistry.FormatHint(QrKind.Component) + ".";
                    return false;
                }
            }
            else
            {
                if (text.IndexOf('|') >= 0)
                {
                    error = "QR linh kiện không hợp lệ: thiếu tiền tố hoặc sai cấu trúc.";
                    return false;
                }
                lot = text;
                tem = 0;
            }

            lot = lot.Trim();
            if (lot.Length == 0 || lot.Length > MaxLotLength)
            {
                error = "QR linh kiện không hợp lệ: LOT trống hoặc dài quá " + MaxLotLength + " ký tự.";
                return false;
            }
            lotNo = lot; temNo = tem;
            return true;
        }

        /// <summary>Khoá định danh một tem để kiểm tra quét trùng: <c>LOT|Tem</c> (tem mới) hoặc <c>LOT</c> (tem cũ / LOT trần).</summary>
        public static string ScanKey(string lotNo, int temNo)
        {
            return temNo > 0 ? lotNo + "|" + temNo.ToString(System.Globalization.CultureInfo.InvariantCulture) : lotNo;
        }

        /// <summary>QR của tem mới theo tiền tố đang được bật trong registry.</summary>
        public static string Format(string lotNo, int temNo)
        {
            return QrKindRegistry.FormatTem(QrKind.Component, lotNo, temNo);
        }

        /// <summary>Chữ in dưới QR cho người đọc: <c>LOT-Tem</c>; tem cũ (LotNo đã có hậu tố -K) in nguyên LotNo.</summary>
        public static string HumanText(string lotNo, int temNo)
        {
            string lot = lotNo ?? string.Empty;
            if (temNo <= 0 || lot.IndexOf('-') >= 0) return lot;
            return lot + "-" + temNo.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        private static bool AllDigits(string s)
        {
            for (int i = 0; i < s.Length; i++) if (s[i] < '0' || s[i] > '9') return false;
            return true;
        }
    }
}
