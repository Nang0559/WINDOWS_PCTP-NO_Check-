using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Shared.Common
{
    /// <summary>Một quy tắc FIFO theo phạm vi. Trường null = "mọi giá trị".</summary>
    public sealed class FifoRule
    {
        public string AreaCode;          // chỉ có ở quy tắc theo Area
        public string LocationAreaCode;  // Area suy ra từ Location (quy tắc theo Location)
        public string LocationNo;
        public string PartNo;
        public bool Enforce;

        public string EffectiveArea { get { return AreaCode ?? LocationAreaCode; } }
    }

    /// <summary>Thứ tự ưu tiên phải khớp dbo.ufn_FVN_FifoDecision (migration 237). Số nhỏ = cụ thể hơn = thắng.</summary>
    public static class FifoPolicyRules
    {
        public const int PartLocation = 1, PartArea = 2, Part = 3, Location = 4, Area = 5, Site = 6;

        public static int Level(string areaCode, string locationNo, string partNo)
        {
            if (!string.IsNullOrEmpty(partNo))
                return !string.IsNullOrEmpty(locationNo) ? PartLocation : !string.IsNullOrEmpty(areaCode) ? PartArea : Part;
            return !string.IsNullOrEmpty(locationNo) ? Location : !string.IsNullOrEmpty(areaCode) ? Area : Site;
        }

        public static int Level(FifoRule rule) { return Level(rule.AreaCode, rule.LocationNo, rule.PartNo); }

        public static string ScopeName(int level)
        {
            switch (level)
            {
                case PartLocation: return "Mã hàng + Location";
                case PartArea: return "Mã hàng + Area";
                case Part: return "Mã hàng (cả Site)";
                case Location: return "Location";
                case Area: return "Area";
                default: return "Cả Site";
            }
        }

        /// <summary>Số quy tắc cụ thể hơn, có thể trùng phạm vi và cho kết quả NGƯỢC với <paramref name="rule"/>.</summary>
        public static int OverrideCount(FifoRule rule, IEnumerable<FifoRule> all)
        {
            if (rule == null) throw new ArgumentNullException(nameof(rule));
            int level = Level(rule);
            return all.Count(o => !ReferenceEquals(o, rule) && Level(o) < level && o.Enforce != rule.Enforce &&
                Compatible(o.PartNo, rule.PartNo) && Compatible(o.LocationNo, rule.LocationNo) &&
                Compatible(o.EffectiveArea, rule.EffectiveArea));
        }

        /// <summary>Luồng thực sự đọc quy tắc này.</summary>
        public static string AppliesTo(FifoRule rule)
        {
            if (Level(rule) == Part) return "Xuất linh kiện (PART) + giao thành phẩm";
            string area = rule.EffectiveArea;
            return string.IsNullOrEmpty(area) || Same(area, "PART")
                ? "Xuất linh kiện (PART)"
                : "CHƯA có luồng nào kiểm theo quy tắc này";
        }

        private static bool Compatible(string a, string b)
        {
            return string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b) || Same(a, b);
        }

        private static bool Same(string a, string b) { return string.Equals(a, b, StringComparison.OrdinalIgnoreCase); }
    }
}
