using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    internal sealed class AiStatRequest
    {
        public AiStatKind Kind;
        public string Bucket;   // null = tự chọn theo độ dài kỳ, "day", "month"
        public string Chart;    // null = loại mặc định của báo cáo
    }

    internal sealed class AiStatPlan
    {
        public readonly List<AiStatRequest> Requests = new List<AiStatRequest>();
        public string Rejection; // khác null: không chạy, hiện lý do
    }

    /// <summary>
    /// Danh mục công cụ thống kê và tham số được phép. Phần thuần (không DB, không UI).
    /// Nguyên tắc: còn từ nào trong câu hỏi mà công cụ không đáp ứng thì từ chối, không trả báo cáo gần giống.
    /// </summary>
    internal static class PctpAiToolCatalog
    {
        private sealed class Tool
        {
            public AiStatKind Kind;
            public string Description, Command;
            public bool OverTime;
            public string[] Charts, Words;
        }

        private static readonly Tool[] Tools =
        {
            new Tool { Kind = AiStatKind.Production, OverTime = true, Charts = new[] { "bar", "line", "combo" },
                Description = "Sản lượng kế hoạch, hoàn thành, tỷ lệ % theo ngày/tháng", Command = "biểu đồ sản lượng theo tháng năm nay",
                Words = new[] { "san luong", "san xuat", "so luong", "ke hoach", "hoan thanh" } },
            new Tool { Kind = AiStatKind.Movement, OverTime = true, Charts = new[] { "stacked", "bar", "line", "area" },
                Description = "Số giao dịch kho theo loại theo ngày/tháng (không phải số lượng)", Command = "biểu đồ giao dịch kho theo tháng năm nay",
                Words = new[] { "bien dong", "nhap xuat", "xuat nhap", "giao dich kho", "so giao dich" } },
            new Tool { Kind = AiStatKind.StockAge, OverTime = false, Charts = new[] { "donut", "pie", "bar" },
                Description = "Số LOT đang tồn theo nhóm tuổi tồn, tại thời điểm hỏi", Command = "biểu đồ tròn tuổi tồn kho",
                Words = new[] { "tuoi ton", "ton kho", "hang ton", "hien tai", "so lot", "ty trong", "co cau" } },
            new Tool { Kind = AiStatKind.Quality, OverTime = true, Charts = new[] { "bar", "line", "combo" },
                Description = "QC đạt / không đạt, tỷ lệ lỗi theo ngày/tháng (không theo nguyên nhân)", Command = "biểu đồ chất lượng QC theo tháng năm nay",
                Words = new[] { "ty le loi", "chat luong", "kiem hang", "qc", "khong dat", "dat" } },
            new Tool { Kind = AiStatKind.Stocktake, OverTime = false, Charts = new[] { "bar", "line", "combo" },
                Description = "Độ khớp của từng đợt kiểm kê", Command = "biểu đồ kiểm kê năm nay",
                Words = new[] { "kiem ke", "do khop", "khop", "lech" } }
        };

        private static readonly string[] Filler =
        {
            "cho toi", "cho minh", "giup toi", "giup minh", "thong ke", "bieu do", "bao cao", "tong hop", "dashboard", "tong quan", "ty le",
            "toi", "minh", "xem", "ve", "hay", "lap", "hien thi", "cua", "cho", "theo", "trong", "va", "voi", "kho", "nhe", "di"
        };

        // Thứ tự quan trọng: cụm dài đứng trước.
        private static readonly (string Words, string Chart)[] ChartWords =
        {
            ("cot va duong", "combo"), ("cot duong", "combo"), ("ket hop", "combo"), ("cot chong", "stacked"),
            ("donut", "donut"), ("tron", "pie"), ("duong", "line"), ("cot", "bar"), ("mien", "area")
        };

        private const string Dates =
            @" (hom nay|hom qua|tuan truoc|tuan nay|thang truoc|thang nay|nam nay|nam ngoai|\d{1,3} ngay (qua|gan day|gan nhat)|" +
            @"thang (1[0-2]|0?[1-9])( nam)?( 20\d\d)?|quy [1-4]( nam)?( 20\d\d)?|nam 20\d\d)(?= )";

        /// <param name="q">Câu hỏi đã qua PctpAiGuides.Normalize.</param>
        public static AiStatPlan Plan(string q, IList<AiStatKind> kinds)
        {
            var plan = new AiStatPlan();
            var tools = Tools.Where(t => kinds.Contains(t.Kind)).ToList();
            string rest = " " + q + " ";
            bool Take(string words)
            {
                bool found = false;
                while (rest.Contains(" " + words + " "))
                {
                    rest = rest.Replace(" " + words + " ", " ");
                    found = true;
                }
                return found;
            }

            int periods = Regex.Matches(rest, Dates).Count;
            rest = Regex.Replace(rest, Dates, "");

            var buckets = new List<string>();
            if (Take("theo thang")) buckets.Add("month");
            if (Take("hang thang")) buckets.Add("month");
            if (Take("theo ngay") | Take("hang ngay")) buckets.Add("day");

            bool trend = Take("xu huong");
            // Từ của chỉ số lấy trước từ chỉ loại biểu đồ.
            foreach (string word in tools.SelectMany(t => t.Words).OrderByDescending(w => w.Length)) Take(word);
            var charts = new List<string>();
            foreach (var chart in ChartWords)
                if (Take(chart.Words)) charts.Add(chart.Chart);
            foreach (string word in Filler) Take(word);

            var problems = new List<string>();
            string left = rest.Trim();
            if (left.Length > 0) problems.Add("chưa hiểu hoặc chưa hỗ trợ phần \"" + left + "\"");
            if (periods > 1) problems.Add("mỗi lần chỉ lọc được một kỳ");
            if (buckets.Distinct().Count() > 1) problems.Add("chỉ gộp được theo ngày hoặc theo tháng");
            if (charts.Count > 1) problems.Add("chỉ chọn được một loại biểu đồ");

            string bucket = buckets.FirstOrDefault();
            string wanted = charts.FirstOrDefault();
            foreach (var tool in tools)
            {
                if (!tool.OverTime && (trend || bucket != null))
                    problems.Add("\"" + tool.Description + "\" không có xu hướng theo thời gian");
                if (tool.Kind == AiStatKind.StockAge && periods > 0)
                    problems.Add("tuổi tồn chỉ tính tại thời điểm hỏi, không lọc theo kỳ");
                if (wanted != null && !tool.Charts.Contains(wanted))
                    problems.Add("loại biểu đồ này không dùng được cho \"" + tool.Description + "\"");
                plan.Requests.Add(new AiStatRequest
                {
                    Kind = tool.Kind,
                    Bucket = bucket ?? (trend && periods == 0 ? "day" : null),
                    Chart = wanted == "combo" ? null : wanted
                });
            }

            if (problems.Count > 0)
            {
                plan.Requests.Clear();
                plan.Rejection = "Chưa vẽ được đúng yêu cầu: " + string.Join("; ", problems.Distinct()) + "." +
                    Environment.NewLine + Help(tools);
            }
            return plan;
        }

        public static string Help() => Help(Tools);

        private static string Help(IEnumerable<Tool> tools) => "Hiện hỗ trợ:" + Environment.NewLine +
            string.Join(Environment.NewLine, tools.Select(t => "- " + t.Description + ". Gõ: " + t.Command));

        /// <summary>Danh mục gửi cho model để gợi ý (model chỉ được chọn mã).</summary>
        public static string ForModel() => string.Join("\n", Tools.Select(t => t.Kind + ": " + t.Description));

        /// <summary>Câu lệnh mẫu của mã model chọn; null nếu mã không có trong danh mục.</summary>
        public static string CommandFor(string id) =>
            Tools.FirstOrDefault(t => string.Equals(t.Kind.ToString(), id, StringComparison.OrdinalIgnoreCase))?.Command;

        /// <summary>Câu xin số liệu / biểu đồ (không phải hỏi cách làm).</summary>
        public static bool WantsStatistics(string q)
        {
            q = " " + q + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            return Has("thong ke", "bieu do", "dashboard") && !Has("quy trinh", "cach", "lam sao", "huong dan");
        }
    }
}

