using System;

namespace PCTP.Shared.Common
{
    /// <summary>
    /// Danh sách mã hàng để chọn khi thêm quy tắc FIFO theo PHẠM VI của quy tắc:
    ///   Mã hàng (cả Site)  → mọi mã IFS của Site;
    ///   Mã hàng + Area      → mọi mã THUỘC Area theo Accounting Group của IFS (có tồn hay chưa),
    ///                         dùng đúng phân loại MES.vw_FVN_ComponentPartClassification (migration 194);
    ///   Mã hàng + Location  → mã đang có tồn ở đúng Location đó (A0 hoặc Rack cụ thể).
    /// Cột StockQty (nguồn: MES.FVN_InventoryBalance, migration 135) chỉ để tham khảo, trừ mức Location là điều kiện lọc.
    /// </summary>
    public static class FifoPartScopeQuery
    {
        public static readonly string[] Areas = { "PART", "WIP", "FG" };

        /// <summary>Area / Location cần lọc cho một mức quy tắc; null khi mức đó không giới hạn theo Area / Location.</summary>
        public static void ScopeOf(int level, string area, string location, out string areaFilter, out string locationFilter)
        {
            areaFilter = null;
            locationFilter = null;
            if (level == FifoPolicyRules.PartArea)
            {
                areaFilter = Required(area, "Area").ToUpperInvariant();
                if (Array.IndexOf(Areas, areaFilter) < 0)
                    throw new ArgumentException("Area không hợp lệ: " + areaFilter);
            }
            else if (level == FifoPolicyRules.PartLocation)
            {
                locationFilter = Required(location, "Location");
            }
        }

        /// <summary>Mô tả phạm vi cho tiêu đề hộp chọn mã hàng.</summary>
        public static string Describe(string site, string areaFilter, string locationFilter)
        {
            if (!string.IsNullOrEmpty(locationFilter)) return "Location " + locationFilter;
            if (!string.IsNullOrEmpty(areaFilter)) return "Area " + areaFilter;
            return "Site " + site;
        }

        /// <summary>Chữ của ô lọc phạm vi; null = mức này không lọc (Mã hàng cả Site: hiện mọi mã).</summary>
        public static string FilterCaption(string areaFilter, string locationFilter)
        {
            if (!string.IsNullOrEmpty(locationFilter)) return "Chỉ mã đang có tồn tại Location " + locationFilter;
            if (!string.IsNullOrEmpty(areaFilter)) return "Chỉ mã thuộc Area " + areaFilter + " (theo Accounting Group IFS)";
            return null;
        }

        /// <summary>
        /// SQL trả (Code, Name, StockQty, InScope) cho toàn bộ danh mục của Site. Tham số: @site, và @area / @loc khi có.
        /// Chuỗi SQL chỉ ghép các đoạn cố định; giá trị Area / Location luôn là tham số.
        /// </summary>
        public static string BuildSql(bool byArea, bool byLocation)
        {
            if (byArea && byLocation)
                throw new ArgumentException("Một quy tắc chỉ giới hạn theo Area hoặc Location, không đồng thời cả hai.");

            string stockJoin = string.Empty;
            string stockWhere = "           WHERE b.SiteCode = @site AND b.OnHandQty > 0";
            string memberJoin = string.Empty;
            string inScope = "CAST(1 AS bit)";
            if (byArea)
            {
                // Tồn hiển thị = tồn ở các Location của Area; còn mã THUỘC Area quyết định bởi Accounting Group.
                stockJoin = "           JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCount = 1 AND la.AreaCode = @area\n";
                memberJoin =
                    "LEFT JOIN (SELECT DISTINCT v.PartNo\n" +
                    "           FROM MES.vw_FVN_ComponentPartClassification v\n" +
                    "           WHERE v.SiteCode = @site AND v.EffectiveSourceAreaCode = @area AND v.Reason <> 'GROUP_NOT_CONFIGURED') m ON m.PartNo = c.Code\n";
                inScope = "CAST(CASE WHEN m.PartNo IS NULL THEN 0 ELSE 1 END AS bit)";
            }
            else if (byLocation)
            {
                stockWhere += " AND b.LocationNo = @loc";
                inScope = "CAST(CASE WHEN s.PartNo IS NULL THEN 0 ELSE 1 END AS bit)";
            }

            return
                "SELECT c.Code, c.Name,\n" +
                "       CAST(ISNULL(s.Qty, 0) AS decimal(18, 3)) AS StockQty,\n" +
                "       " + inScope + " AS InScope\n" +
                "FROM dbo.vFVN_PCTP_ItemCatalog c\n" +
                "LEFT JOIN (SELECT b.PartNo, SUM(b.OnHandQty) AS Qty\n" +
                "           FROM MES.FVN_InventoryBalance b\n" +
                stockJoin +
                stockWhere + "\n" +
                "           GROUP BY b.PartNo) s ON s.PartNo = c.Code\n" +
                memberJoin +
                "WHERE c.SiteCode = @site AND LEN(c.Code) > 0\n" +
                "ORDER BY InScope DESC, CASE WHEN s.PartNo IS NULL THEN 1 ELSE 0 END, c.Code";
        }

        private static string Required(string value, string what)
        {
            string v = (value ?? string.Empty).Trim();
            if (v.Length == 0) throw new ArgumentException("Chọn " + what + " trước khi chọn mã hàng.");
            return v;
        }
    }
}
