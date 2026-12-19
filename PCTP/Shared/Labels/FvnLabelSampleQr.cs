using System;
using System.Collections.Generic;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// QR mẫu theo FVN v3 cho trình xem trước / thiết kế layout tem (UNIFIED_LABEL_STANDARD.md §4, §13 #19).
    /// Chỉ dùng cho dữ liệu MẪU: LabelId là UUID cố định, không đi qua allocator và không được ghi vào DB.
    /// Không dựng chuỗi QR cũ (FVN1| / FVN-HU: / FVN-OUT-PALLET:) ở bất kỳ catalog nào.
    /// </summary>
    public static class FvnLabelSampleQr
    {
        /// <summary>QR v3 mẫu; <paramref name="seq"/> (1..n) chỉ để các dòng mẫu có LabelId khác nhau.</summary>
        public static string Build(string labelCategory, string labelType, string partNo, string lotNo, decimal quantity, string uom = "PCS", int seq = 1)
        {
            return FvnLabelCodec.Encode(new FvnLabelSnapshot
            {
                LabelId = new Guid(0, 0, 0, 0, 0, 0, 0, 0, 0, (byte)(seq >> 8), (byte)seq).ToString("D"),
                LabelCategory = labelCategory,
                LabelType = labelType,
                PartNo = Clean(partNo, "(PartNo)", FvnLabelCodec.MaxPartNoLength),
                Site = "SAMPLE",
                Contents = new List<FvnLabelContent> { new FvnLabelContent(Clean(lotNo, "(LOT)", FvnLabelCodec.MaxLotNoLength), quantity <= 0m ? 1m : quantity, uom) }
            });
        }

        private static string Clean(string s, string fallback, int max)
        {
            s = (s ?? string.Empty).Trim();
            if (s.Length == 0) return fallback;
            return s.Length > max ? s.Substring(0, max) : s;
        }
    }
}
