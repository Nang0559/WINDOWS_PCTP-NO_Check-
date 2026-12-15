using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Chuẩn hóa LineNo của MỘT phiếu đặt hàng khi file có nhiều ngày đặt (OrderDate theo dòng, migration 211).
    /// Thực tế file hay nhóm theo ngày đặt và đánh lại LineNo từ 1 cho mỗi ngày; LineNo là khóa trong PO nên không thể trùng.
    ///   * LineNo không trùng                        → giữ nguyên.
    ///   * LineNo trùng nhưng khác OrderDate         → đánh lại 1..n theo (OrderDate, LineNo gốc, thứ tự trong file).
    ///   * cùng LineNo + cùng OrderDate (dòng lặp)   → ném lỗi: đây là dữ liệu sai, không tự đoán.
    /// Không phụ thuộc DevExpress / SQL để kiểm thử được.
    /// </summary>
    public static class ComponentPoLineNormalizer
    {
        /// <param name="lines">LineNo và OrderDate của từng dòng theo thứ tự trong file.</param>
        /// <param name="renumbered">true nếu LineNo bị đánh lại.</param>
        /// <returns>LineNo mới, cùng thứ tự với <paramref name="lines"/>.</returns>
        public static int[] Normalize(IList<KeyValuePair<int, DateTime>> lines, out bool renumbered)
        {
            if (lines == null) throw new ArgumentNullException("lines");
            renumbered = false;
            var result = lines.Select(l => l.Key).ToArray();

            if (result.Distinct().Count() == result.Length) return result;

            var sameDay = lines
                .Select((l, i) => new { l.Key, Day = l.Value.Date })
                .GroupBy(x => new { x.Key, x.Day })
                .FirstOrDefault(g => g.Count() > 1);
            if (sameDay != null)
                throw new ArgumentException("Trùng LineNo " + sameDay.Key.Key + " trong cùng ngày đặt " +
                    sameDay.Key.Day.ToString("dd/MM/yyyy", CultureInfo.InvariantCulture) + ".");

            var order = Enumerable.Range(0, lines.Count)
                .OrderBy(i => lines[i].Value.Date)
                .ThenBy(i => lines[i].Key)
                .ThenBy(i => i)
                .ToList();
            for (int n = 0; n < order.Count; n++) result[order[n]] = n + 1;
            renumbered = true;
            return result;
        }
    }
}
