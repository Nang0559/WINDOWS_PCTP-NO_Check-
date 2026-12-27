using System;
using PCTP.Shared.Labels;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public enum DeliveryScanLabelKind { FvnV3, LegacyFvnGrammar, Other }

    /// <summary>
    /// Quy tắc nhận tem khi giao hàng: tem FVN chỉ nhận chuẩn v3 (FVN| JSON hoặc FVN3C|). Các văn phạm FVN cũ (FVN1|, FVNFG|, FVN-HU:, FVNG|...)
    /// và chuỗi FVN| không giải mã được bị từ chối. Ngoại lệ nghiệp vụ còn lại (tem không bắt đầu bằng FVN: tem FCC 4 phần, tem khách, tem LOT thường)
    /// đi tiếp vào các bộ kiểm tra hiện có. Tem HU FVN v3 chỉ được quét trong phiên giao MES (có khóa HU), không qua DocQR cũ.
    /// </summary>
    public static class DeliveryScanLabelPolicy
    {
        private static readonly string[] LegacyFvnPrefixes = { "FVN1|", "FVNFG|", "FVNG|", "FVN-HU:", "FVN-HU|", "FVN-LOT:", "FVN-LOT|" };

        public static DeliveryScanLabelKind Classify(string raw)
        {
            string t = (raw ?? string.Empty).Trim();
            if (FvnLabelCodec.IsReference(t)) return DeliveryScanLabelKind.FvnV3;   // FVN3R|, FVN3RF|, FVN3RW|: nội dung nằm trong CSDL
            // "FVN3" gồm cả FVN3C|, FVN3CF|, FVN3CW|; dạng hỏng phải bị từ chối, không được rơi về tem không-FVN.
            if (t.StartsWith("FVN3", StringComparison.Ordinal) || t.StartsWith(FvnLabelCodec.Prefix, StringComparison.Ordinal))
            {
                FvnLabelSnapshot s; string error;
                return FvnLabelCodec.TryDecode(t, out s, out error) ? DeliveryScanLabelKind.FvnV3 : DeliveryScanLabelKind.LegacyFvnGrammar;
            }
            foreach (string prefix in LegacyFvnPrefixes)
                if (t.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return DeliveryScanLabelKind.LegacyFvnGrammar;
            return DeliveryScanLabelKind.Other;
        }

        /// <summary>Luồng giao cũ (DocQRScanEngine): null = được quét tiếp.</summary>
        public static string LegacyDocQrError(string raw)
        {
            switch (Classify(raw))
            {
                case DeliveryScanLabelKind.FvnV3:
                    return "Tem HU FVN v3 phải quét trong phiên giao MES (có khóa HU/LOT); luồng giao cũ không nhận.";
                case DeliveryScanLabelKind.LegacyFvnGrammar:
                    return "Tem FVN định dạng cũ hoặc không hợp lệ không còn được nhận. Chuẩn hiện hành: FVN v3 (FVN| hoặc FVN3C|).";
                default:
                    return null;
            }
        }

        /// <summary>Phiên giao MES: nhận FVN v3 và tem không-FVN theo ngoại lệ nghiệp vụ; từ chối văn phạm FVN cũ. null = hợp lệ.</summary>
        public static string SessionError(string raw)
        {
            return Classify(raw) == DeliveryScanLabelKind.LegacyFvnGrammar
                ? "Tem FVN định dạng cũ hoặc không hợp lệ không còn được nhận. Chuẩn hiện hành: FVN v3 (FVN| hoặc FVN3C|)."
                : null;
        }
    }
}
