using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.AI
{
    internal sealed class AiFinding
    {
        public string Key, BaselineKey, Rule, PartNo, Detail;
        public decimal Quantity;
    }

    internal sealed class AiMovement
    {
        public long Id;
        public string PartNo, Type;
        public decimal Quantity;
        public DateTime AtUtc;
    }

    internal static class PctpAiAnomaly
    {
        public const int MinHistory = 10;
        public const decimal Factor = 10m;

        public const int MinSilentDays = 7;
        public const int MaxSilentDays = 30;

        // Nguồn tiêu hao / giao hàng, khớp danh sách mặc định ở migration 364.
        private static readonly HashSet<string> DemandTypes = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "ISSUE/DELIVERY", "ISSUE/PRODUCTION_CONSUME", "ISSUE/PRODUCTION_OPERATION",
            "ISSUE/GIAOHANG_KHACH", "ISSUE/CNK_DELIVERY", "ISSUE/CNK_PICK"
        };

        /// <summary>Mã đang tiêu hao đều rồi ngừng hẳn (lâu hơn 3 lần nhịp thường lệ).</summary>
        public static List<AiFinding> Stopped(string site, IList<AiMovement> history, DateTime nowUtc)
        {
            var result = new List<AiFinding>();
            if (history == null) return result;

            var demand = history.Where(m => m != null && !string.IsNullOrWhiteSpace(m.PartNo) &&
                m.Type != null && DemandTypes.Contains(m.Type));
            foreach (var group in demand.GroupBy(m => m.PartNo))
            {
                DateTime[] days = group.Select(m => m.AtUtc.AddHours(7).Date).Distinct().OrderBy(d => d).ToArray();
                if (days.Length < MinHistory) continue;

                int[] gaps = days.Skip(1).Select((d, i) => (d - days[i]).Days).OrderBy(x => x).ToArray();
                int usual = gaps[gaps.Length / 2];
                DateTime last = days[days.Length - 1];
                int silent = (nowUtc.AddHours(7).Date - last).Days;
                if (silent <= Math.Max(MinSilentDays, usual * 3) || silent > MaxSilentDays) continue;

                result.Add(new AiFinding
                {
                    Key = "STOP|" + site + "|" + group.Key + "|" + last.ToString("yyyyMMdd"),
                    Rule = "Ngừng phát sinh",
                    PartNo = group.Key,
                    Detail = "không xuất dùng " + silent + " ngày (thường " + usual +
                        " ngày/lần), lần cuối " + last.ToString("dd/MM")
                });
            }
            return result;
        }

        public static List<AiFinding> Outliers(string site, IList<AiMovement> history, DateTime sinceUtc,
            IDictionary<string, decimal> accepted)
        {
            var result = new List<AiFinding>();
            if (history == null) return result;

            foreach (var group in history.Where(m => m != null && !string.IsNullOrWhiteSpace(m.PartNo) &&
                         !string.IsNullOrWhiteSpace(m.Type)).GroupBy(m => new { m.PartNo, m.Type }))
            {
                var items = group.ToList();
                if (items.Count <= MinHistory) continue;
                decimal[] sorted = items.Select(m => Math.Abs(m.Quantity)).OrderBy(x => x).ToArray();
                string baseline = site + "|" + group.Key.PartNo + "|" + group.Key.Type;
                decimal allowed = 0m;
                if (accepted != null) accepted.TryGetValue(baseline, out allowed);

                foreach (var item in items.Where(m => m.AtUtc >= sinceUtc))
                {
                    decimal quantity = Math.Abs(item.Quantity);
                    int removedAt = Array.BinarySearch(sorted, quantity);
                    if (removedAt < 0) continue;
                    int low = (items.Count - 2) / 2;
                    int high = (items.Count - 1) / 2;
                    int lowIndex = low < removedAt ? low : low + 1;
                    int highIndex = high < removedAt ? high : high + 1;
                    decimal median = (sorted[lowIndex] + sorted[highIndex]) / 2m;
                    if (median <= 0m || quantity <= median * Factor || quantity <= allowed) continue;

                    result.Add(new AiFinding
                    {
                        Key = "QTY|" + site + "|" + item.Id,
                        BaselineKey = baseline,
                        Rule = "Số lượng bất thường",
                        PartNo = group.Key.PartNo,
                        Quantity = quantity,
                        Detail = group.Key.Type + " " + quantity.ToString("#,##0.##") +
                            " (thường khoảng " + median.ToString("#,##0.##") + "), giao dịch " +
                            item.Id + " lúc " + item.AtUtc.ToLocalTime().ToString("dd/MM HH:mm")
                    });
                }
            }
            return result;
        }
    }
}