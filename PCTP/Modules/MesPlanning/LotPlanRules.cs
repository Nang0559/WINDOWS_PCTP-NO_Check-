using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text;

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

    /// <summary>Quy tắc khóa chống lặp của chứng từ tách/ghép HU (N-06). Thuần C# để kiểm thử.</summary>
    public static class OperationKeyRules
    {
        /// <summary>Độ dài tối đa của khóa gốc khi lập chứng từ; chừa chỗ cho hậu tố -R&lt;n&gt; trong nvarchar(180).</summary>
        public const int MaxDraftBaseLength = 170;
        /// <summary>Độ dài tối đa của khóa gốc ở <c>ResolveAttemptKey</c> (tham số tra cứu nvarchar(150)).</summary>
        public const int MaxAttemptBaseLength = 150;

        /// <summary>
        /// Không bao giờ cắt cụt khóa: khóa dài hơn <paramref name="max"/> giữ phần đầu (để trigger còn nhận tiền tố LOTPLAN-&lt;id&gt;-)
        /// và nối SHA-256 của TOÀN BỘ khóa. Khóa đủ ngắn giữ nguyên.
        /// </summary>
        public static string Bound(string key, int max)
        {
            if (key == null) throw new ArgumentNullException("key");
            if (max < 100) throw new ArgumentOutOfRangeException("max");
            string value = key.Trim();
            if (value.Length <= max) return value;
            using (SHA256 sha = SHA256.Create())
            {
                string hash = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(value))).Replace("-", string.Empty);
                return value.Substring(0, max - hash.Length - 1) + "#" + hash;
            }
        }

        /// <summary>
        /// Chọn khóa khi lập chứng từ. <paramref name="attempts"/> là (khóa, trạng thái) của các lần trước, cũ nhất đứng đầu.
        /// Còn chứng từ chưa hủy: dùng lại khóa của nó (giữ hành vi phát lại, kể cả bản nháp đã in tem).
        /// Mọi lần trước đều CANCELLED: cấp hậu tố -R&lt;n&gt; vì chứng từ đã hủy không ghi sổ được nữa.
        /// </summary>
        public static string ForDraft(string baseKey, IList<KeyValuePair<string, string>> attempts)
        {
            if (attempts == null || attempts.Count == 0) return baseKey;
            for (int i = attempts.Count - 1; i >= 0; i--)
                if (!string.Equals((attempts[i].Value ?? string.Empty).Trim(), "CANCELLED", StringComparison.OrdinalIgnoreCase))
                    return attempts[i].Key;
            return baseKey + "-R" + attempts.Count;
        }
    }
}
