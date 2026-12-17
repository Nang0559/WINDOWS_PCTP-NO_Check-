using System;
using PCTP.Shared;

namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    /// <summary>
    /// QR tem linh kiện (mô hình LOT tập trung): <c>FVN1|LotNo|TemNo</c> cho tem phát hành từ migration 221,
    /// <c>FVN1|LotNo</c> cho tem cũ (LotNo cũ dạng ...3-87-1 giữ nguyên, TemNo = 0 nghĩa là QR không mang số tem).
    /// Không dùng tiền tố FVN2: FVN2| đã là QR palet (FVN2|PalletNo) và tem công đoạn (FVN2|LabelCode|LOT|OperationNo).
    /// Chỉ so khớp CHÍNH XÁC: LotNo cũ bắt đầu bằng 16 ký tự của LotNo mới nên không bao giờ được cắt/so khớp theo tiền tố.
    /// </summary>
    public static class ComponentLabelQr
    {
        /// <summary>Tiền tố cũ, vẫn đọc được. Tiền tố sinh ra do <see cref="QrKindRegistry.EmitPrefix"/> quyết định.</summary>
        public const string Prefix = "FVN1|";
        public const int MaxLotLength = 120;

        /// <param name="requirePrefix">true: bắt buộc FVN1| (nhận hàng). false: chấp nhận thêm LOT trần (tem in tay, xuất linh kiện).</param>
        /// <param name="temNo">0 khi QR không mang số tem (tem cũ hoặc LOT trần).</param>
        public static bool TryParse(string raw, bool requirePrefix, out string lotNo, out int temNo, out string error)
        {
            lotNo = string.Empty; temNo = 0; error = null;
            string text = (raw ?? string.Empty).Trim();
            string usedPrefix = text.StartsWith(Prefix, StringComparison.OrdinalIgnoreCase) ? Prefix
                : text.StartsWith("FVN|", StringComparison.OrdinalIgnoreCase) ? "FVN|" : null;
            bool hasPrefix = usedPrefix != null;
            if (requirePrefix && !hasPrefix) { error = "QR linh kiện không hợp lệ. Tem phải có định dạng FVN1|LOT hoặc FVN1|LOT|SỐ_TEM."; return false; }
            if (hasPrefix) text = text.Substring(usedPrefix.Length).Trim();

            string[] parts = text.Split('|');
            if (parts.Length > 2) { error = "QR linh kiện không hợp lệ: chỉ được có LOT và số tem (FVN1|LOT|SỐ_TEM)."; return false; }
            string lot = parts[0].Trim();
            if (lot.Length == 0 || lot.Length > MaxLotLength) { error = "QR linh kiện không hợp lệ: LOT trống hoặc dài quá " + MaxLotLength + " ký tự."; return false; }
            if (!hasPrefix && parts.Length == 2) { error = "QR linh kiện không hợp lệ: thiếu tiền tố FVN1|."; return false; }

            int tem = 0;
            if (parts.Length == 2)
            {
                string t = parts[1].Trim();
                if (t.Length == 0 || t.Length > 9 || !AllDigits(t) || !int.TryParse(t, out tem) || tem <= 0)
                { error = "QR linh kiện không hợp lệ: số tem phải là số nguyên dương."; return false; }
            }
            lotNo = lot; temNo = tem;
            return true;
        }

        /// <summary>Khoá định danh một tem để kiểm tra quét trùng: <c>LOT|Tem</c> (tem mới) hoặc <c>LOT</c> (tem cũ / LOT trần).</summary>
        public static string ScanKey(string lotNo, int temNo)
        {
            return temNo > 0 ? lotNo + "|" + temNo.ToString(System.Globalization.CultureInfo.InvariantCulture) : lotNo;
        }

        /// <summary>QR của tem mới: <c>FVN1|LOT|Tem</c>.</summary>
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
