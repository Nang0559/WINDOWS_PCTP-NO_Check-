using System;

namespace PCTP.Shared.Common
{
    /// <summary>
    /// Danh sách mã hàng để chọn khi thêm quy tắc FIFO phải theo PHẠM VI của quy tắc:
    ///   Mã hàng (cả Site)  → mã có tồn tại Site;
    ///   Mã hàng + Area      → mã có tồn trong Area đó (slot có FVN_InventoryAreaSlot.AreaCode = Area);
    ///   Mã hàng + Location  → mã có tồn trong Location đó (slot có vị trí MES chính FVN_SlotMesLocation.LocationNo = Location).
    /// Cùng cách xác định Area / Location mà quy tắc FIFO dùng khi trừ kho (migration 237, 096): slot → Area / Location.
    /// Mã không có tồn vẫn được trả về (InScope = 0) để đặt quy tắc trước; màn hình mặc định chỉ hiện mã có tồn.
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

        /// <summary>
        /// SQL trả (Code, Name, StockQty, InScope) cho toàn bộ danh mục, tồn tính theo phạm vi. Tham số: @site, và @area / @loc khi có.
        /// Chuỗi SQL chỉ ghép các đoạn cố định; giá trị Area / Location luôn là tham số.
        /// </summary>
        public static string BuildSql(bool byArea, bool byLocation)
        {
            if (byArea && byLocation)
                throw new ArgumentException("Một quy tắc chỉ giới hạn theo Area hoặc Location, không đồng thời cả hai.");

            string join = string.Empty;
            if (byArea)
                join = "JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode = sl.SiteCode AND a.SlotId = sl.SlotId AND a.IsActive = 1 AND a.AreaCode = @area\n";
            else if (byLocation)
                join = "JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode = sl.SiteCode AND sm.SlotId = sl.SlotId AND sm.IsPrimary = 1 AND sm.IsActive = 1 AND sm.LocationNo = @loc\n";

            return
                "SELECT c.Code, c.Name,\n" +
                "       CAST(ISNULL(s.Qty, 0) AS decimal(18, 3)) AS StockQty,\n" +
                "       CAST(CASE WHEN s.ItemCode IS NULL THEN 0 ELSE 1 END AS bit) AS InScope\n" +
                "FROM dbo.vFVN_PCTP_ItemCatalog c\n" +
                "LEFT JOIN (SELECT sl.ItemCode, SUM(CAST(sl.Quantity AS decimal(18, 3))) AS Qty\n" +
                "           FROM dbo.FVN_SlotLot sl\n" +
                "           " + join.Replace("\n", "\n           ") +
                "           WHERE sl.SiteCode = @site AND sl.Quantity > 0\n" +
                "           GROUP BY sl.ItemCode) s ON s.ItemCode = c.Code\n" +
                "WHERE LEN(c.Code) > 0\n" +
                "ORDER BY CASE WHEN s.ItemCode IS NULL THEN 1 ELSE 0 END, c.Code";
        }

        private static string Required(string value, string what)
        {
            string v = (value ?? string.Empty).Trim();
            if (v.Length == 0) throw new ArgumentException("Chọn " + what + " trước khi chọn mã hàng.");
            return v;
        }
    }
}
