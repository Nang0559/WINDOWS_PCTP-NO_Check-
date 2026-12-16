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