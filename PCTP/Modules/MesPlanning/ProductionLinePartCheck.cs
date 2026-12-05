using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Pure validation for the production-line/part gate. A line without a synchronized
    /// part list fails closed; comparison ignores case and surrounding whitespace.
    /// </summary>
    public sealed class ProductionLinePartCheck
    {
        private const int MaxDisplayedParts = 20;

        private ProductionLinePartCheck(bool lineHasPartList, IList<string> unknownParts)
        {
            LineHasPartList = lineHasPartList;
            UnknownParts = unknownParts ?? new List<string>();
            IsOk = lineHasPartList && UnknownParts.Count == 0;
        }

        public bool IsOk { get; private set; }
        public bool LineHasPartList { get; private set; }
        public IList<string> UnknownParts { get; private set; }

        public static ProductionLinePartCheck Evaluate(IEnumerable<string> allowedParts, IEnumerable<string> requestedParts)
        {
            var allowed = new HashSet<string>(
                (allowedParts ?? Enumerable.Empty<string>())
                    .Select(Normalize)
                    .Where(x => x.Length > 0),
                StringComparer.OrdinalIgnoreCase);

            bool hasList = allowed.Count > 0;
            var unknown = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (string raw in requestedParts ?? Enumerable.Empty<string>())
            {
                string part = (raw ?? string.Empty).Trim();
                if (part.Length == 0) continue;
                if (!allowed.Contains(part) && seen.Add(part))
                    unknown.Add(part);
            }

            return new ProductionLinePartCheck(hasList, unknown);
        }

        public string Describe(string siteCode, string productionLineCode)
        {
            if (!LineHasPartList)
                return "Chuyền " + (productionLineCode ?? string.Empty).Trim()
                    + " tại Site " + (siteCode ?? string.Empty).Trim()
                    + " chưa có danh sách mã hàng đồng bộ PRODUCTION_LINE_PART từ IFS. Hệ thống từ chối upload để tránh cho phép tất cả mã hàng.";

            if (UnknownParts.Count == 0) return string.Empty;

            string shown = string.Join(", ", UnknownParts.Take(MaxDisplayedParts));
            if (UnknownParts.Count > MaxDisplayedParts) shown += ", ...";

            return "Chuyền " + (productionLineCode ?? string.Empty).Trim()
                + " tại Site " + (siteCode ?? string.Empty).Trim()
                + " không được sản xuất " + UnknownParts.Count + " mã hàng ngoài danh sách PRODUCTION_LINE_PART: "
                + shown + ". Vui lòng kiểm tra danh sách mã hàng theo chuyền trong IFS hoặc tạo điều chỉnh MES có phê duyệt.";
        }

        private static string Normalize(string value)
        {
            return (value ?? string.Empty).Trim();
        }
    }
}
