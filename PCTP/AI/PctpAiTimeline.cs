using PCTP.Modules.BaoCao.UI;
using PCTP.Security;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.AI
{
    /// <summary>Timeline truy vết LOT cho trợ lý: dùng lại đúng builder và control của màn Truy xuất, không qua model.</summary>
    internal static class PctpAiTimeline
    {
        public static bool TryParse(string question, out string lot, out string part)
        {
            lot = part = null;
            if (question.StartsWith("/")) return false;
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            if (Has("quy trinh", "cach", "lam sao", "huong dan")) return false;
            if (!Has("timeline", "truy vet", "truy xuat", "lich su lot")) return false;

            string text = question;
            Match p = Regex.Match(text, @"\b(?:mã hàng|mã|part)\s*:?\s+([A-Za-z0-9][A-Za-z0-9\-_.]{4,})", RegexOptions.IgnoreCase);
            if (p.Success && p.Groups[1].Value.Any(char.IsDigit))
            {
                part = p.Groups[1].Value.TrimEnd('.');
                text = text.Remove(p.Index, p.Length);
            }
            // LOT: chuỗi từ 10 ký tự, có ít nhất 4 chữ số, không phải ngày. LOT ghép cách nhau bằng dấu phẩy.
            var lots = Regex.Matches(text, @"[A-Za-z0-9][A-Za-z0-9\-_/.]{9,}").Cast<Match>()
                .Select(m => m.Value.TrimEnd('.'))
                .Where(v => v.Count(char.IsDigit) >= 4 && !Regex.IsMatch(v, @"^\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}$"))
                .ToList();
            if (lots.Count == 0) return false;
            lot = string.Join(",", lots);
            return true;
        }

        public static async Task<TraceTimelineResult> FindAsync(string lot, string part)
        {
            if (UserSession.Current == null || !UserSession.Current.HasPermission("REPORT.TRACEABILITY", "VIEW"))
                throw new InvalidOperationException("Bạn cần quyền xem truy xuất (REPORT.TRACEABILITY/VIEW).");
            return await LotTraceTimelineBuilderFactory.CreateDefault()
                .BuildForLotAsync(lot, part, null, null, CancellationToken.None);
        }
    }

    internal sealed class FormAiTimelineView : Form
    {
        public FormAiTimelineView(string title, IList<TraceTimelineNode> nodes)
        {
            Text = title;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(900, 760);
            var timeline = new TraceTimelineControl { Dock = DockStyle.Fill };
            Controls.Add(timeline);
            Load += (s, e) => timeline.SetNodes(nodes, "Không có sự kiện nào.");
        }
    }
}
