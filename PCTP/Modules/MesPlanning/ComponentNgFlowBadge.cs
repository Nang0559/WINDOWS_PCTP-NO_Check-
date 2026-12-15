using System;
using System.Collections.Generic;

namespace PCTP.Modules.MesPlanning
{
    public enum ComponentNgBadgeLevel { None, Info, Warn, Alert }

    /// <summary>Một phiếu NG linh kiện (rút gọn) để tính badge trên node XỬ LÝ NG LINH KIỆN.</summary>
    public sealed class ComponentNgTicketState
    {
        public int PendingLineCount;
        public int LineCount;
        /// <summary>REQUESTED | PARTIAL | ISSUED | CANCELLED; null nếu chưa có yêu cầu giao bù.</summary>
        public string ReplacementStatus;
    }

    public sealed class ComponentNgBadge
    {
        public ComponentNgBadgeLevel Level;
        public string Text = string.Empty;
        public string Tooltip = string.Empty;
    }

    /// <summary>Tính badge cho node NG. Hàm thuần, không phụ thuộc UI/DB.</summary>
    public static class ComponentNgFlowBadge
    {
        public static ComponentNgBadge Evaluate(IEnumerable<ComponentNgTicketState> tickets)
        {
            int open = 0, pendingLines = 0, waitingReplacement = 0, noLines = 0;
            if (tickets != null)
            {
                foreach (var t in tickets)
                {
                    if (t == null) continue;
                    open++;
                    if (t.PendingLineCount > 0) pendingLines += t.PendingLineCount;
                    if (t.LineCount == 0) noLines++;
                    if (string.Equals(t.ReplacementStatus, "REQUESTED", StringComparison.Ordinal) ||
                        string.Equals(t.ReplacementStatus, "PARTIAL", StringComparison.Ordinal)) waitingReplacement++;
                }
            }
            var badge = new ComponentNgBadge();
            if (open == 0) return badge;
            badge.Tooltip = open + " phiếu NG đang mở | " + pendingLines + " dòng đang cách ly chờ xử lý | " +
                waitingReplacement + " yêu cầu giao bù chờ kho cấp | " + noLines + " phiếu chưa có dòng NG";
            if (pendingLines > 0) { badge.Level = ComponentNgBadgeLevel.Alert; badge.Text = Cap(pendingLines); }
            else if (waitingReplacement > 0 || noLines > 0) { badge.Level = ComponentNgBadgeLevel.Warn; badge.Text = Cap(waitingReplacement + noLines); }
            else { badge.Level = ComponentNgBadgeLevel.Info; badge.Text = Cap(open); }
            return badge;
        }

        public static string Cap(int n)
        {
            return n > 9 ? "9+" : n.ToString();
        }
    }
}
