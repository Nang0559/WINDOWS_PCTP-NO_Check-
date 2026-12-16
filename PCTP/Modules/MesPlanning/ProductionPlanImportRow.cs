using System;
using System.Collections.Generic;
using System.Linq;
namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionPlanImportRow
    {
        public string SiteCode { get; set; }
        public string PlanNo { get; set; }
        public DateTime PlanDate { get; set; }
        public int LineNo { get; set; }
        public string ShiftCode { get; set; }
        public string ProductionLineCode { get; set; }
        public string ProductPartNo { get; set; }
        public string ProductPartSource { get; set; } = "IFS";
        public decimal PlannedQty { get; set; }
        public string UomCode { get; set; }
        public DateTime? PlannedStart { get; set; }
        public DateTime? PlannedEnd { get; set; }
    }

    /// <summary>
    /// Kết quả kiểm tra "mã hàng có thuộc chuyền không" theo IFS Production Line by Part (IFS.FVN_ProductionLinePart, migration 173).
    /// Chuyền chưa có danh sách mã hàng đồng bộ thì KHÔNG coi là "cho phép tất cả": phải đồng bộ PRODUCTION_LINE_PART trước.
    /// </summary>
    public sealed class ProductionLinePartCheck
    {
        public const int MaxListed = 20;

        public bool LineHasPartList { get; private set; }
        /// <summary>Mã hàng (đã Trim, không trùng, giữ thứ tự xuất hiện trong file) không thuộc chuyền.</summary>
        public IList<string> UnknownParts { get; private set; }
        public bool IsOk { get { return LineHasPartList && UnknownParts.Count == 0; } }

        public static ProductionLinePartCheck Evaluate(IEnumerable<string> assignedParts, IEnumerable<string> requestedParts)
        {
            var assigned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (assignedParts != null)
                foreach (string part in assignedParts)
                    if (!string.IsNullOrWhiteSpace(part)) assigned.Add(part.Trim());

            var unknown = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (requestedParts != null)
                foreach (string part in requestedParts)
                {
                    string p = (part ?? string.Empty).Trim();
                    if (p.Length == 0 || !seen.Add(p)) continue;
                    if (!assigned.Contains(p)) unknown.Add(p);
                }
            return new ProductionLinePartCheck { LineHasPartList = assigned.Count > 0, UnknownParts = unknown };
        }

        public string Describe(string siteCode, string lineCode)
        {
            if (!LineHasPartList)
                return "Chuyền " + lineCode + " (Site " + siteCode + ") chưa có danh sách mã hàng từ IFS Production Line by Part. " +
                       "Hãy đồng bộ nhóm PRODUCTION_LINE_PART (Đồng bộ IFS) rồi thử lại.";
            if (UnknownParts.Count == 0) return string.Empty;
            int shown = Math.Min(MaxListed, UnknownParts.Count);
            return UnknownParts.Count + " mã hàng không thuộc chuyền " + lineCode + " (Site " + siteCode + ") theo IFS Production Line by Part: " +
                   string.Join(", ", UnknownParts.Take(shown)) + (UnknownParts.Count > shown ? ", ..." : string.Empty) +
                   ". Sửa file Excel hoặc cập nhật gán mã hàng - chuyền trong IFS rồi đồng bộ lại.";
        }
    }
}
