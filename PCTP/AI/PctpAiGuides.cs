using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

namespace PCTP.AI
{
    /// <summary>
    /// Câu trả lời soạn sẵn cho câu hỏi quy trình (AI\Knowledge\*.md, đi kèm bản build).
    /// Khớp thì trả nguyên văn, không qua model: đúng tên menu, đúng xuống dòng, không bịa.
    /// </summary>
    internal static class PctpAiGuides
    {
        internal sealed class Guide
        {
            public readonly List<string[]> Matches = new List<string[]>();
            public string FlowKey;
            public string Body;
        }

        // Câu hỏi có ý "cách làm"; câu hỏi số liệu / báo lỗi vẫn chuyển cho model.
        private static readonly string[] HowTo = { "quy trinh", "cach", "lam sao", "lam the nao", "the nao", "cac buoc", "huong dan", "luu do", "so do" };
        private static readonly string[] Trouble = { "loi", "khong duoc", "khong thay", "bi sai" };

        public static Guide Find(string question, string folder = null)
        {
            folder = folder ?? Path.Combine(AppContext.BaseDirectory, "AI", "Knowledge");
            if (!Directory.Exists(folder)) return null;
            string q = " " + Normalize(question) + " ";
            if (!HowTo.Any(x => q.Contains(" " + x + " ")) || Trouble.Any(x => q.Contains(" " + x + " "))) return null;
            var words = new HashSet<string>(q.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries));

            Guide best = null;
            int bestScore = 0;
            foreach (string path in Directory.GetFiles(folder, "*.md").OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
            {
                Guide guide = Parse(File.ReadAllText(path, Encoding.UTF8));
                foreach (string[] match in guide.Matches)
                    if (match.Length > bestScore && match.All(words.Contains)) { best = guide; bestScore = match.Length; }
            }
            return best;
        }

        private static Guide Parse(string text)
        {
            var guide = new Guide();
            string[] lines = text.Replace("\r", string.Empty).Split('\n');
            int i = 0;
            for (; i < lines.Length && lines[i] != "---"; i++)
            {
                if (lines[i].StartsWith("match:"))
                    guide.Matches.Add(Normalize(lines[i].Substring(6)).Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries));
                else if (lines[i].StartsWith("flow:"))
                    guide.FlowKey = lines[i].Substring(5).Trim();
            }
            guide.Body = string.Join(Environment.NewLine, lines.Skip(i + 1)).Trim();
            return guide;
        }

        /// <summary>Chữ thường, bỏ dấu tiếng Việt và dấu câu.</summary>
        internal static string Normalize(string value)
        {
            var result = new StringBuilder();
            foreach (char c in (value ?? string.Empty).ToLowerInvariant().Normalize(NormalizationForm.FormD))
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark) continue;
                result.Append(c == 'đ' ? 'd' : char.IsLetterOrDigit(c) ? c : ' ');
            }
            return string.Join(" ", result.ToString().Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries));
        }
    }
}
