using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    /// <summary>Câu hỏi nội dung BOM: tra IFS snapshot (chỉ đọc), không qua model.</summary>
    internal static class PctpAiBom
    {
        internal sealed class Result
        {
            public string Site, PartNo, Text;   // PartNo != null: đã xác định được mã cha
            public AiReport Report;             // có khi hỏi chi tiết linh kiện
        }

        /// <summary>Hỏi linh kiện của một thành phẩm: mua / BTP, tồn, lệnh sản xuất, PO.</summary>
        public static bool IsComponentQuestion(string question, bool hasLastPart)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            if (Has("quy trinh", "cach", "lam sao", "lam the nao", "huong dan", "tao", "loi", "thong ke")) return false;
            bool subject = Has("linh kien", "vat tu", "ban thanh pham", "btp");
            bool bom = Has("bom", "cau truc san pham");
            bool product = bom || Has("thanh pham", "thanh phan", "san pham") || (hasLastPart && Has("nay", "do", "tren"));
            return (subject && product) || (bom && Has("ton", "po", "lenh"));
        }

        public static bool IsBomQuestion(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            // Hỏi cách thao tác, báo lỗi, thống kê thì để luồng cũ xử lý.
            return Has("bom", "cau truc san pham") &&
                !Has("quy trinh", "cach", "lam sao", "lam the nao", "huong dan", "tao", "loi", "thong ke", "bao nhieu");
        }

        public static Result Find(string question, bool detail = false, string lastPart = null)
        {
            AuthorizationGuard.Demand("MES.BOM_VIEW", "VIEW");
            string site = AppSettingsSiteContext.Default.SiteCode;
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");

            const string effective = " h.SiteCode = @site AND h.EffectiveInDate <= @today" +
                " AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= @today)";
            using var connection = new SqlConnection(cs);
            connection.Open();

            // 1. Câu hỏi có chứa đúng một mã cha nào không (lấy mã dài nhất).
            var found = new List<string>();
            using (var command = new SqlCommand("SELECT DISTINCT h.PartNo FROM IFS.BomHeader h WHERE" + effective +
                " AND CHARINDEX(h.PartNo, @question) > 0", connection))
            {
                command.Parameters.AddWithValue("@site", site);
                command.Parameters.AddWithValue("@today", DateTime.Today);
                command.Parameters.AddWithValue("@question", question);
                using var reader = command.ExecuteReader();
                while (reader.Read()) found.Add(reader.GetString(0));
            }
            // Mã phải đứng riêng, tránh khớp một đoạn của mã khác.
            string part = found.OrderByDescending(p => p.Length).FirstOrDefault(p => Regex.IsMatch(question,
                @"(?<![\w\-./])" + Regex.Escape(p) + @"(?![\w\-]|[./]\w)", RegexOptions.IgnoreCase));
            // "thành phẩm này": dùng mã vừa hỏi. Có gõ mã khác (không có BOM) thì không tự thay.
            if (part == null && detail && !Regex.IsMatch(question, @"\d{3,}")) part = lastPart;
            if (part != null && detail) return Components(connection, site, part);
            if (part != null)
                return new Result { Site = site, PartNo = part, Text = "Đã mở cây BOM của " + part + " (Site " + site + ")." };

            // 2. Không có mã: liệt kê các mã có BOM để người dùng chọn.
            bool assy = (" " + PctpAiGuides.Normalize(question) + " ").Contains(" assy ");
            var text = new StringBuilder();
            int count = 0;
            using (var command = new SqlCommand(
                "SELECT TOP (31) h.PartNo, MAX(ISNULL(pc.Description, ip.Description)) FROM IFS.BomHeader h " +
                "LEFT JOIN IFS.PartCatalog pc ON pc.PartNo = h.PartNo " +
                "LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = h.PartNo WHERE" + effective +
                (assy ? " AND (pc.Description LIKE '%ASSY%' OR ip.Description LIKE '%ASSY%' OR h.PartNo LIKE '%ASSY%')" : "") +
                " GROUP BY h.PartNo ORDER BY h.PartNo", connection))
            {
                command.Parameters.AddWithValue("@site", site);
                command.Parameters.AddWithValue("@today", DateTime.Today);
                using var reader = command.ExecuteReader();
                while (reader.Read())
                    if (++count <= 30) text.AppendLine("- " + reader.GetString(0) + "  " + Convert.ToString(reader.GetValue(1)));
            }
            string label = assy ? " Assy" : "";
            return new Result
            {
                Site = site,
                Text = count == 0
                    ? "Không tìm thấy mã" + label + " nào có BOM hiệu lực ở Site " + site + "."
                    : "Các mã" + label + " có BOM ở Site " + site + (count > 30 ? " (30 mã đầu)" : "") + ":" + Environment.NewLine +
                        text + (detail ? "Gõ \"linh kiện BOM <mã>\" để xem tồn, lệnh sản xuất, PO." : "Gõ \"BOM <mã>\" để mở cây BOM.")
            };
        }

        private static Result Components(SqlConnection connection, string site, string part)
        {
            bool Can(string function) => UserSession.Current != null && UserSession.Current.HasPermission(function, "VIEW");
            bool stock = Can("WAREHOUSE.STOCK_VIEW"), order = Can("MES.PRODUCTION_EXECUTION"), po = Can("WAREHOUSE.COMPONENT_RECEIPT");

            // Cấp 1 của BOM hiệu lực, chọn revision / alternative giống màn Cấu trúc sản phẩm.
            string sql = @"
;WITH H AS (
    SELECT TOP (1) h.EngChgLevel, h.BomTypeDb, ISNULL(a.AlternativeNo, N'*') AS AlternativeNo
    FROM IFS.BomHeader h
    LEFT JOIN IFS.BomAlternative a ON a.SiteCode = h.SiteCode AND a.PartNo = h.PartNo
        AND a.EngChgLevel = h.EngChgLevel AND a.BomTypeDb = h.BomTypeDb
    WHERE h.SiteCode = @site AND h.PartNo = @part AND h.EffectiveInDate <= @today
        AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= @today)
    ORDER BY CASE WHEN a.AlternativeNo = '*' THEN 0 ELSE 1 END, h.EffectiveInDate DESC, h.EngChgLevel DESC, a.AlternativeNo
), C AS (
    SELECT c.ComponentContract AS SiteCode, c.ComponentPartNo AS PartNo, SUM(c.QtyPerAssembly) AS Qty
    FROM IFS.BomComponent c
    JOIN H ON H.EngChgLevel = c.EngChgLevel AND H.BomTypeDb = c.BomTypeDb AND H.AlternativeNo = c.AlternativeNo
    WHERE c.SiteCode = @site AND c.PartNo = @part AND c.EffectiveInDate <= @today
        AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= @today)
    GROUP BY c.ComponentContract, c.ComponentPartNo
)
SELECT C.PartNo AS [Mã linh kiện], ip.Description AS [Tên],
    CASE WHEN k.PartNo IS NULL OR k.Reason = 'GROUP_NOT_CONFIGURED' THEN N'Chưa phân loại'
         WHEN k.EffectiveSupplyMode = 'BUY' THEN N'Mua'
         WHEN k.EffectiveSourceAreaCode = 'WIP' THEN N'Bán thành phẩm'
         ELSE N'Thành phẩm tự SX' END AS [Loại],
    C.Qty AS [Định mức], ip.UnitMeas AS [ĐVT]" +
                (stock ? @",
    ISNULL(s.OnHand, 0) AS [Tồn], ISNULL(s.Available, 0) AS [Khả dụng]" : "") +
                (order ? @",
    ISNULL(o.Running, 0) AS [Lệnh đang chạy], ISNULL(o.Waiting, 0) AS [Lệnh chờ chạy], ISNULL(o.Remaining, 0) AS [SL còn SX]" : "") +
                (po ? @",
    ISNULL(p.PoCount, 0) AS [PO chưa nhận đủ], ISNULL(p.Remaining, 0) AS [SL PO còn thiếu]" : "") + @"
FROM C
LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode = C.SiteCode AND ip.PartNo = C.PartNo
LEFT JOIN MES.vw_FVN_ComponentPartClassification k ON k.SiteCode = C.SiteCode AND k.PartNo = C.PartNo" +
                (stock ? @"
OUTER APPLY (SELECT SUM(b.OnHandQty) AS OnHand, SUM(b.FifoAvailableQty) AS Available
    FROM MES.vw_FVN_InventoryLotBalance b WHERE b.SiteCode = C.SiteCode AND b.PartNo = C.PartNo) s" : "") +
                (order ? @"
OUTER APPLY (SELECT SUM(CASE WHEN x.Status = 'RUNNING' THEN 1 ELSE 0 END) AS Running,
        SUM(CASE WHEN x.Status <> 'RUNNING' THEN 1 ELSE 0 END) AS Waiting,
        SUM(CASE WHEN x.PlannedQty > x.CompletedQty THEN x.PlannedQty - x.CompletedQty ELSE 0 END) AS Remaining
    FROM MES.FVN_ProductionOrder x WHERE x.SiteCode = C.SiteCode AND x.ProductPartNo = C.PartNo
        AND x.Status IN ('CREATED','RELEASED','RUNNING','PAUSED')) o" : "") +
                (po ? @"
OUTER APPLY (SELECT COUNT(DISTINCT h.PurchaseOrderId) AS PoCount, SUM(l.OrderQty - l.ReceivedQty) AS Remaining
    FROM MES.FVN_ComponentPurchaseOrderLine l
    JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId = l.PurchaseOrderId
    WHERE h.SiteCode = C.SiteCode AND l.PartNo = C.PartNo AND l.OrderQty > l.ReceivedQty
        AND h.Status IN ('RELEASED','PARTIALLY_RECEIVED')) p" : "") + @"
ORDER BY [Loại], C.PartNo;";

            var table = new DataTable();
            using (var command = new SqlCommand(sql, connection) { CommandTimeout = 30 })
            {
                command.Parameters.AddWithValue("@site", site);
                command.Parameters.AddWithValue("@part", part);
                command.Parameters.AddWithValue("@today", DateTime.Today);
                using var reader = command.ExecuteReader();
                table.Load(reader);
            }
            if (table.Rows.Count == 0)
                return new Result { Site = site, PartNo = part, Text = "BOM của " + part + " chưa có linh kiện hiệu lực." };

            string N(DataRow r, string column) => Convert.ToDecimal(r[column]).ToString("#,##0.###");
            var text = new StringBuilder();
            text.AppendLine("Linh kiện cấp 1 của " + part + " (Site " + site + "): " + table.Rows.Count + " mã.");
            foreach (DataRow r in table.Rows.Cast<DataRow>().Take(15))
            {
                text.AppendLine();
                text.AppendLine("• " + r["Mã linh kiện"] + " | " + r["Loại"] + " | định mức " + N(r, "Định mức") + " " + r["ĐVT"]);
                if (stock) text.AppendLine("   Tồn " + N(r, "Tồn") + ", khả dụng " + N(r, "Khả dụng"));
                if (order && (Convert.ToInt32(r["Lệnh đang chạy"]) > 0 || Convert.ToInt32(r["Lệnh chờ chạy"]) > 0))
                    text.AppendLine("   Lệnh SX: " + r["Lệnh đang chạy"] + " đang chạy, " + r["Lệnh chờ chạy"] + " chờ / tạm dừng, còn " + N(r, "SL còn SX"));
                if (po && Convert.ToInt32(r["PO chưa nhận đủ"]) > 0)
                    text.AppendLine("   PO chưa nhận đủ: " + r["PO chưa nhận đủ"] + " PO, còn " + N(r, "SL PO còn thiếu"));
            }
            if (table.Rows.Count > 15) text.AppendLine().AppendLine("... xem đủ trong bảng.");
            text.AppendLine();
            text.AppendLine("Không ghi dòng lệnh SX / PO nghĩa là không có lệnh mở / PO còn thiếu trong MES.");
            var hidden = new List<string>();
            if (!stock) hidden.Add("tồn kho");
            if (!order) hidden.Add("lệnh sản xuất");
            if (!po) hidden.Add("PO");
            if (hidden.Count > 0) text.AppendLine("Bạn chưa có quyền xem: " + string.Join(", ", hidden) + ".");

            return new Result
            {
                Site = site, PartNo = part, Text = text.ToString().TrimEnd(),
                Report = new AiReport
                {
                    Title = "Linh kiện của " + part, Table = table, ArgumentColumn = "Mã linh kiện",
                    ChartColumns = new string[0], ChartType = "none"
                }
            };
        }
    }
}
