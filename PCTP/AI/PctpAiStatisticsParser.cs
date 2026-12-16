using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    internal enum AiStatKind { Production, Movement, StockAge, Quality, Stocktake }

    /// <summary>Phần thuần (không DB, không UI): nhận diện câu hỏi thống kê, kỳ báo cáo và pivot dữ liệu.</summary>
    internal static class PctpAiStatisticsParser
    {
        /// <param name="q">Câu hỏi đã qua PctpAiGuides.Normalize.</param>
        /// <returns>Danh sách rỗng: không phải câu hỏi thống kê của nhóm này.</returns>
        public static List<AiStatKind> Detect(string q)
        {
            q = " " + q + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            var kinds = new List<AiStatKind>();
            if (Has("quy trinh", "cach", "lam sao", "huong dan", "po", "firm", "ncc", "nha cung cap", "giao hang")) return kinds;
            if (!Has("thong ke", "bieu do", "bao cao", "tong hop", "dashboard", "tong quan", "ty le")) return kinds;

            if (Has("san luong", "san xuat")) kinds.Add(AiStatKind.Production);
            if (Has("bien dong", "nhap xuat", "xuat nhap", "giao dich kho", "xuat kho", "nhap kho")) kinds.Add(AiStatKind.Movement);
            if (Has("ton kho", "tuoi ton", "hang ton")) kinds.Add(AiStatKind.StockAge);
            if (Has("qc", "chat luong", "ty le loi", "kiem hang")) kinds.Add(AiStatKind.Quality);
            if (Has("kiem ke")) kinds.Add(AiStatKind.Stocktake);

            // "dashboard kho" không nêu mảng nào: lấy tất cả.
            if (kinds.Count == 0 && Has("dashboard", "tong quan"))
                kinds.AddRange((AiStatKind[])Enum.GetValues(typeof(AiStatKind)));
            return kinds;
        }

        /// <summary>Kỳ báo cáo [From, To] tính cả hai đầu. Không nêu kỳ: 30 ngày gần nhất.</summary>
        /// <param name="question">Câu hỏi gốc (cần dấu / của ngày, tháng).</param>
        public static (DateTime From, DateTime To) Period(string question, string q, DateTime today)
        {
            q = " " + q + " ";
            bool Has(string words) => q.Contains(" " + words + " ");
            DateTime month = new DateTime(today.Year, today.Month, 1);
            DateTime monday = today.AddDays(-(((int)today.DayOfWeek + 6) % 7));

            if (Has("hom nay")) return (today, today);
            if (Has("hom qua")) return (today.AddDays(-1), today.AddDays(-1));
            if (Has("tuan truoc")) return (monday.AddDays(-7), monday.AddDays(-1));
            if (Has("tuan nay")) return (monday, today);
            if (Has("thang nay")) return (month, today);
            if (Has("thang truoc")) return (month.AddMonths(-1), month.AddDays(-1));
            if (Has("nam nay")) return (new DateTime(today.Year, 1, 1), today);
            if (Has("nam ngoai")) return (new DateTime(today.Year - 1, 1, 1), new DateTime(today.Year - 1, 12, 31));

            Match m = Regex.Match(q, @" (\d{1,3}) ngay (qua|gan day|gan nhat) ");
            if (m.Success) return (today.AddDays(1 - Math.Max(1, int.Parse(m.Groups[1].Value))), today);

            m = Regex.Match(question, @"th[aá]ng\s+(1[0-2]|0?[1-9])(?!\d)(?:\s*(?:/|-|năm|nam)?\s*(20\d\d))?", RegexOptions.IgnoreCase);
            if (m.Success)
            {
                var from = new DateTime(Year(m.Groups[2], today), int.Parse(m.Groups[1].Value), 1);
                return (from, from.AddMonths(1).AddDays(-1));
            }
            m = Regex.Match(question, @"qu[yý]\s+([1-4])(?!\d)(?:\s*(?:/|-|năm|nam)?\s*(20\d\d))?", RegexOptions.IgnoreCase);
            if (m.Success)
            {
                var from = new DateTime(Year(m.Groups[2], today), int.Parse(m.Groups[1].Value) * 3 - 2, 1);
                return (from, from.AddMonths(3).AddDays(-1));
            }
            m = Regex.Match(q, @" nam (20\d\d) ");
            if (m.Success)
            {
                int year = int.Parse(m.Groups[1].Value);
                return (new DateTime(year, 1, 1), new DateTime(year, 12, 31));
            }
            return (today.AddDays(-29), today);
        }

        private static int Year(Group group, DateTime today) => group.Success ? int.Parse(group.Value) : today.Year;

        /// <summary>Dạng dài (nhãn, nhóm, số) thành mỗi nhóm một cột để vẽ nhiều series. Dạng khác giữ nguyên.</summary>
        public static DataTable Pivot(DataTable source)
        {
            if (source.Columns.Count != 3 || source.Rows.Count == 0) return source;
            if (source.Columns[1].DataType != typeof(string)) return source;
            Type[] numeric = { typeof(int), typeof(long), typeof(short), typeof(decimal), typeof(double), typeof(float) };
            if (!numeric.Contains(source.Columns[2].DataType)) return source;

            var rows = source.Rows.Cast<DataRow>().ToList();
            var names = rows.Select(r => Convert.ToString(r[1])).Distinct().ToList();
            string label = source.Columns[0].ColumnName;
            // Quá nhiều nhóm, hoặc tên nhóm trùng cột nhãn: biểu đồ không đọc được.
            if (names.Count > 8 || names.Any(n => n.Length == 0 || string.Equals(n, label, StringComparison.OrdinalIgnoreCase))
                || names.Distinct(StringComparer.OrdinalIgnoreCase).Count() != names.Count
                || rows.Select(r => Convert.ToString(r[0])).Distinct().Count() == rows.Count) return source;

            var table = new DataTable();
            table.Columns.Add(label, typeof(string));
            foreach (string name in names) table.Columns.Add(name, typeof(decimal));
            foreach (var group in rows.GroupBy(r => Convert.ToString(r[0])))
            {
                DataRow row = table.NewRow();
                row[0] = group.Key;
                foreach (string name in names)
                    row[name] = group.Where(r => Convert.ToString(r[1]) == name && !r.IsNull(2))
                        .Sum(r => Convert.ToDecimal(r[2], CultureInfo.InvariantCulture));
                table.Rows.Add(row);
            }
            return table;
        }
    }
}
