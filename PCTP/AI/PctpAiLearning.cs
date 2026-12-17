using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using PCTP.Security;

namespace PCTP.AI
{
    internal sealed class PctpAiLearning
    {
        private readonly string _folder;

        public PctpAiLearning(string folder = null)
        {
            long userId = UserSession.Current == null ? 0L : UserSession.Current.UserId;
            _folder = folder ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "PCTP", "AI", "Learning", "User-" + userId.ToString(CultureInfo.InvariantCulture));
        }

        private string Questions => Path.Combine(_folder, "questions.tsv");
        private string Dismissed => Path.Combine(_folder, "dismissed.tsv");

        private static List<string[]> Read(string path) => File.Exists(path)
            ? File.ReadAllLines(path, Encoding.UTF8).Select(l => l.Split('\t'))
                .Where(x => x.Length >= 2 && !string.IsNullOrWhiteSpace(x[0])).ToList()
            : new List<string[]>();

        private void Write(string path, IEnumerable<string[]> rows)
        {
            Directory.CreateDirectory(_folder);
            string temp = path + ".tmp";
            File.WriteAllLines(temp, rows.Select(r => string.Join("\t", r.Select(Clean))), Encoding.UTF8);
            if (File.Exists(path)) File.Replace(temp, path, null);
            else File.Move(temp, path);
        }

        private static string Clean(string value) =>
            (value ?? "").Replace('\t', ' ').Replace('\r', ' ').Replace('\n', ' ').Trim();

        public string Find(string question)
        {
            string key = PctpAiGuides.Normalize(question);
            return Read(Questions).LastOrDefault(r => r[0] == key)?[1];
        }

        public bool Teach(string question, string command)
        {
            string key = PctpAiGuides.Normalize(question);
            if (key.Length == 0 || string.IsNullOrWhiteSpace(command) || Runs(question) || !Runs(command))
                return false;
            var rows = Read(Questions).Where(r => r[0] != key).ToList();
            rows.Add(new[] { key, command.Trim() });
            Write(Questions, rows);
            return true;
        }

        public bool Forget(string question)
        {
            string key = PctpAiGuides.Normalize(question);
            var rows = Read(Questions);
            int removed = rows.RemoveAll(r => r[0] == key);
            if (removed > 0) Write(Questions, rows);
            return removed > 0;
        }

        private static bool Runs(string command)
        {
            string q = PctpAiGuides.Normalize(command);
            var kinds = PctpAiStatisticsParser.Detect(q);
            return kinds.Count > 0 && PctpAiToolCatalog.Plan(q, kinds).Rejection == null;
        }

        public void Dismiss(AiFinding finding, string user, string reason)
        {
            if (finding == null || string.IsNullOrWhiteSpace(finding.Key)) return;
            var rows = Read(Dismissed);
            rows.RemoveAll(r => r[0] == finding.Key);
            rows.Add(new[] { finding.Key, finding.BaselineKey ?? "",
                finding.Quantity.ToString(CultureInfo.InvariantCulture), user ?? "",
                DateTime.Now.ToString("s", CultureInfo.InvariantCulture), reason ?? "" });
            Write(Dismissed, rows);
        }

        public HashSet<string> DismissedKeys() =>
            new HashSet<string>(Read(Dismissed).Select(r => r[0]), StringComparer.Ordinal);

        public const int AcceptedDays = 90;

        // Ngưỡng "đã xác nhận là bình thường" hết hạn sau 90 ngày để một đơn lớn không che cảnh báo mãi.
        public Dictionary<string, decimal> AcceptedQuantities(DateTime? now = null)
        {
            DateTime since = (now ?? DateTime.Now).AddDays(-AcceptedDays);
            var result = new Dictionary<string, decimal>(StringComparer.Ordinal);
            foreach (var group in Read(Dismissed).Where(r => r.Length >= 5 && r[1].Length > 0 &&
                         DateTime.TryParse(r[4], CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTime at) &&
                         at >= since).GroupBy(r => r[1]))
            {
                decimal max = 0m;
                foreach (var row in group)
                    if (decimal.TryParse(row[2], NumberStyles.Number, CultureInfo.InvariantCulture, out decimal value))
                        max = Math.Max(max, value);
                result[group.Key] = max;
            }
            return result;
        }
    }
}