using System;
using System.Collections.Generic;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Kết quả kiểm tra một thùng được quét vào kế hoạch cấp phát theo LOT.</summary>
    public enum LotScanDecision { Reject = 0, Ok = 1, NeedSplit = 2 }

    /// <summary>
    /// Quy tắc phần dư CHẶT (đã chốt cho linh kiện và thành phẩm): thùng lớn hơn phần cần lấy thì PHẢI tách, phần dư in tem mới
    /// (HU mới, STT kế tiếp); tem luôn khớp số lượng thật. Thuần C# (không DB) để kiểm thử.
    /// </summary>
    public static class LotPlanRules
    {
        /// <summary>Quyết định theo SL thùng (<paramref name="avail"/>) và SL còn cần của LOT (<paramref name="need"/>).</summary>
        public static LotScanDecision Decide(decimal avail, decimal need)
        {
            if (avail <= 0m || need <= 0m) return LotScanDecision.Reject;
            return avail <= need ? LotScanDecision.Ok : LotScanDecision.NeedSplit;
        }

        /// <summary>Các phần tách khi thùng lớn hơn phần cần: [phần lấy, phần dư]. Phần lấy luôn đứng trước (Outputs[0]).</summary>
        public static IList<decimal> SplitParts(decimal avail, decimal need)
        {
            if (Decide(avail, need) != LotScanDecision.NeedSplit)
                throw new InvalidOperationException("Chỉ tách khi thùng lớn hơn phần cần lấy.");
            return new List<decimal> { need, avail - need };
        }

        public static LotScanDecision Parse(string decision)
        {
            switch ((decision ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "OK": return LotScanDecision.Ok;
                case "NEED_SPLIT": return LotScanDecision.NeedSplit;
                default: return LotScanDecision.Reject;
            }
        }

        /// <summary>Kế hoạch từ 2 LOT trở lên (hoặc nhiều thùng) cần chứng từ MERGE để ra tem ghép; một thùng thì dùng thẳng thùng đó.</summary>
        public static bool NeedsMerge(int sourceHuCount) { return sourceHuCount > 1; }
    }
}
