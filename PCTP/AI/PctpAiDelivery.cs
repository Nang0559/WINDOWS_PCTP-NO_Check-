using PCTP.Modules.MesPlanning;
using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    /// <summary>
    /// Dòng chảy: yêu cầu giao -> tồn thành phẩm -> lệnh sản xuất -> linh kiện (tồn, PO). Chỉ đọc, không qua model.
    /// Đơn giao lấy từ FgFlowService (cùng nguồn Control Tower FG, tự kiểm quyền SHIPPING.FG_TOWER).
    /// </summary>
    internal static class PctpAiDelivery
    {
        private const int MaxProducts = 50;

        public static bool IsQuestion(string question, bool hasLast)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            if (Has("quy trinh", "cach", "lam sao", "lam the nao", "huong dan", "tao", "loi", "po", "nha cung cap", "ncc")) return false;
            if (Has("yeu cau giao", "don giao", "don hang", "giao hang", "can giao", "ke hoach giao", "tre", "qua han", "rui ro")) return true;
            // Hỏi tiếp "linh kiện cần dùng cho các đơn này".
            return hasLast && !Has("bom") && Has("linh kien", "vat tu") && Has("nay", "do", "tren", "can dung");
        }


        public static bool IsLateRiskQuestion(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            return (q.Contains(" tre ") || q.Contains(" qua han ") || q.Contains(" rui ro "))
                && (q.Contains(" giao ") || q.Contains(" don ") || q.Contains(" hang "));
        }

        public static AiReport LateRisk()
        {
            var session = UserSession.Current;
            if (session == null || !session.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW"))
                throw new UnauthorizedAccessException("Bạn cần quyền WAREHOUSE.STOCK_VIEW/VIEW để xem rủi ro giao hàng.");
            string site = AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(site) || !session.CanWorkInSite(site) ||
                !session.HasDataScope("WAREHOUSE.STOCK_VIEW", "SITE", site, site))
                throw new UnauthorizedAccessException("Tài khoản không có phạm vi dữ liệu kho tại Site đang chọn.");
            PctpAiScope.DemandWholeSite("WAREHOUSE.STOCK_VIEW", site);

            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var table = new DataTable();
            using (var connection = new SqlConnection(cs))
            {
                connection.Open();
                using (var generate = new SqlCommand("MES.usp_FVN_AI_DeliveryRisk_Generate", connection))
                {
                    generate.CommandType = CommandType.StoredProcedure;
                    generate.CommandTimeout = 30;
                    generate.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                    generate.ExecuteNonQuery();
                }
                using (var score = new SqlCommand("MES.usp_FVN_AI_Risk_Score", connection))
                {
                    score.CommandType = CommandType.StoredProcedure;
                    score.CommandTimeout = 45;
                    score.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                    score.ExecuteNonQuery();
                }
                using (var command = new SqlCommand(@"
SELECT TOP(50) DeliverySessionLineId,CustomerNo,PartNo,RequiredQty,ShippedQty,RemainingQty,
       DueAt,HoursToDue,RuleRiskProbability,RiskBand,SessionStatus,OrderSource
FROM MES.vw_FVN_AiDeliveryRiskFeatures
WHERE SiteCode=@site AND SessionStatus IN('OPEN','PREPARING')
  AND RemainingQty>0 AND DueAt<=DATEADD(DAY,7,SYSUTCDATETIME())
ORDER BY RuleRiskProbability DESC,DueAt,DeliverySessionLineId;", connection))
                {
                    command.CommandTimeout = 30;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    using (var adapter = new SqlDataAdapter(command)) adapter.Fill(table);
                }
            }

            var text = new StringBuilder();
            text.AppendLine("Rủi ro trễ giao trong 7 ngày tới – Site " + site + ": " + table.Rows.Count + " dòng đang mở.");
            text.AppendLine("Điểm hiện tại là baseline luật theo thời gian còn lại đến DueAt và lượng chưa giao; chưa phải mô hình ML đã huấn luyện.");
            foreach (DataRow row in table.Rows.Cast<DataRow>().Take(15))
            {
                text.AppendLine("• " + row["PartNo"] + " / phiên " + row["DeliverySessionLineId"] +
                    ": còn " + Convert.ToDecimal(row["RemainingQty"]).ToString("#,##0.###") +
                    ", hạn " + Convert.ToDateTime(row["DueAt"]).ToString("dd/MM HH:mm") +
                    ", xác suất baseline " + (Convert.ToDecimal(row["RuleRiskProbability"]) * 100m).ToString("0.0") +
                    "% (" + row["RiskBand"] + ").");
            }
            text.AppendLine("Khi phiên giao được xác nhận, AI chấm kết quả bằng ClosedAtUtc so với DueAt. Phiên bị hủy không được chấm.");
            return new AiReport
            {
                Title = "Rủi ro trễ giao – 7 ngày",
                Table = table,
                ArgumentColumn = table.Columns.Contains("PartNo") ? "PartNo" : null,
                ChartColumns = new[] { "RemainingQty", "RuleRiskProbability" },
                ChartType = "bar",
                Text = text.ToString().TrimEnd()
            };
        }

        public static bool WantsComponents(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            return q.Contains(" linh kien ") || q.Contains(" vat tu ");
        }

        /// <summary>Khoảng ngày trong câu hỏi; không nêu thì trả về fallback.</summary>
        public static (DateTime From, DateTime To) Period(string question, (DateTime From, DateTime To) fallback)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            DateTime today = DateTime.Today;
            Match date = Regex.Match(question, @"\b(\d{1,2})/(\d{1,2})(?:/(\d{4}))?\b");
            if (date.Success)
            {
                string value = date.Groups[1].Value + "/" + date.Groups[2].Value + "/" +
                    (date.Groups[3].Success ? date.Groups[3].Value : today.Year.ToString());
                if (!DateTime.TryParseExact(value, "d/M/yyyy", CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTime day))
                    throw new ArgumentException("Ngày không hợp lệ, hãy gõ dạng ngày/tháng.");
                return (day, day);
            }
            if (q.Contains(" ngay mai ")) return (today.AddDays(1), today.AddDays(1));
            if (q.Contains(" hom nay ")) return (today, today);
            if (q.Contains(" tuan ")) return (today, today.AddDays(6));
            if (q.Contains(" hom qua ") || q.Contains(" thang ")) throw new ArgumentException("Hỏi được: hôm nay, ngày mai, tuần này (7 ngày tới) hoặc một ngày dd/MM.");
            return fallback;
        }

        public static AiReport Find(DateTime from, DateTime to, bool components)
        {
            if (UserSession.Current == null || !UserSession.Current.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW"))
                throw new InvalidOperationException("Bạn cần quyền xem tồn kho để đối chiếu yêu cầu giao.");
            string site = AppSettingsSiteContext.Default.SiteCode;
            bool canOrder = UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", "VIEW");

            FgFlowSnapshot snapshot = MesFgFlowComposition.Create().GetSnapshot(site, from, to);
            var need = snapshot.Grid.Rows.Cast<DataRow>()
                .Where(r => Convert.ToString(r["FlowStage"]) == "ORDER" && Convert.ToString(r["StatusCode"]) == "PENDING" && !r.IsNull("Qty"))
                .GroupBy(r => Convert.ToString(r["PartNo"]).Trim(), StringComparer.OrdinalIgnoreCase)
                .Select(g => new { Part = g.Key, Qty = g.Sum(r => Convert.ToDecimal(r["Qty"])) })
                .Where(x => x.Part.Length > 0 && x.Qty > 0)
                .ToList();

            string period = from == to ? "ngày " + from.ToString("dd/MM/yyyy") : "từ " + from.ToString("dd/MM") + " đến " + to.ToString("dd/MM/yyyy");
            string warning = string.IsNullOrEmpty(snapshot.OrderWarning) ? "" : Environment.NewLine + "CẢNH BÁO: " + snapshot.OrderWarning;

            var table = new DataTable();
            table.Columns.Add("Mã hàng", typeof(string));
            foreach (string name in new[] { "Cần giao", "Tồn TP khả dụng", "Thiếu" }) table.Columns.Add(name, typeof(decimal));
            if (canOrder) table.Columns.Add("Lệnh SX đang mở còn lại", typeof(decimal));
            table.Columns.Add("Có BOM", typeof(bool));

            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            using (var connection = new SqlConnection(cs))
            {
                connection.Open();
                foreach (var x in need)
                {
                    using var command = new SqlCommand(@"
SELECT
    ISNULL((SELECT SUM(FifoAvailableQty) FROM MES.vw_FVN_InventoryLotBalance WHERE SiteCode = @site AND PartNo = @part), 0),
    ISNULL((SELECT SUM(CASE WHEN PlannedQty > CompletedQty THEN PlannedQty - CompletedQty ELSE 0 END) FROM MES.FVN_ProductionOrder
        WHERE SiteCode = @site AND ProductPartNo = @part AND Status IN ('CREATED','RELEASED','RUNNING','PAUSED')), 0),
    CASE WHEN EXISTS (SELECT 1 FROM IFS.BomHeader WHERE SiteCode = @site AND PartNo = @part AND EffectiveInDate <= @today
        AND (EffectiveOutDate IS NULL OR EffectiveOutDate >= @today)) THEN 1 ELSE 0 END;", connection);
                    command.Parameters.AddWithValue("@site", site);
                    command.Parameters.AddWithValue("@part", x.Part);
                    command.Parameters.AddWithValue("@today", DateTime.Today);
                    using var reader = command.ExecuteReader();
                    reader.Read();
                    decimal stock = Convert.ToDecimal(reader.GetValue(0));
                    DataRow row = table.NewRow();
                    row["Mã hàng"] = x.Part;
                    row["Cần giao"] = x.Qty;
                    row["Tồn TP khả dụng"] = stock;
                    row["Thiếu"] = Math.Max(0m, x.Qty - stock);
                    if (canOrder) row["Lệnh SX đang mở còn lại"] = Convert.ToDecimal(reader.GetValue(1));
                    row["Có BOM"] = Convert.ToInt32(reader.GetValue(2)) == 1;
                    table.Rows.Add(row);
                }
            }

            var rows = table.Rows.Cast<DataRow>().OrderByDescending(r => (decimal)r["Thiếu"]).ToList();
            var shortage = rows.Where(r => (decimal)r["Thiếu"] > 0).ToList();
            string F(object value) => Convert.ToDecimal(value).ToString("#,##0.###");
            var text = new StringBuilder();
            text.AppendLine("Yêu cầu giao chưa xuất, " + period + " (Site " + site + "): " + rows.Count + " mã, " + shortage.Count + " mã thiếu tồn.");

            if (!components)
            {
                foreach (DataRow r in shortage.Take(15))
                    text.AppendLine("• " + r["Mã hàng"] + ": cần " + F(r["Cần giao"]) + ", tồn " + F(r["Tồn TP khả dụng"]) + ", thiếu " + F(r["Thiếu"]) +
                        (canOrder ? ", lệnh SX mở " + F(r["Lệnh SX đang mở còn lại"]) : "") + ((bool)r["Có BOM"] ? "" : " (chưa thấy BOM)"));
                if (shortage.Count > 0) text.AppendLine("Hỏi tiếp \"linh kiện cần dùng cho các đơn này\" để xem linh kiện.");
                DataTable sorted = rows.Count > 0 ? rows.CopyToDataTable() : table;
                return new AiReport
                {
                    Title = "Yêu cầu giao " + period, Table = sorted, ArgumentColumn = "Mã hàng",
                    ChartColumns = new[] { "Cần giao", "Tồn TP khả dụng", "Thiếu" }, ChartType = "bar",
                    Text = text.ToString().TrimEnd() + warning
                };
            }

            // Linh kiện cấp 1 cho phần thành phẩm còn thiếu, cộng gộp giữa các thành phẩm.
            var total = new DataTable();
            var noBom = new List<string>();
            var byPart = new Dictionary<string, DataRow>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow product in shortage.Take(MaxProducts))
            {
                string code = (string)product["Mã hàng"];
                DataTable bom = (bool)product["Có BOM"] ? PctpAiBom.Find("BOM " + code, true).Report?.Table : null;
                if (bom == null) { noBom.Add(code); continue; }
                if (total.Columns.Count == 0)
                {
                    total = bom.Clone();
                    foreach (DataColumn column in total.Columns) { column.ReadOnly = false; column.AllowDBNull = true; }
                    total.Columns["Định mức"].ColumnName = "Cần dùng";
                    if (total.Columns.Contains("Khả dụng")) total.Columns.Add("Còn thiếu sau PO", typeof(decimal));
                }
                foreach (DataRow source in bom.Rows)
                {
                    string key = (string)source["Mã linh kiện"];
                    if (!byPart.TryGetValue(key, out DataRow target))
                    {
                        target = total.NewRow();
                        foreach (DataColumn column in bom.Columns)
                            if (column.ColumnName != "Định mức") target[column.ColumnName] = source[column];
                        target["Cần dùng"] = 0m;
                        total.Rows.Add(target);
                        byPart[key] = target;
                    }
                    target["Cần dùng"] = Convert.ToDecimal(target["Cần dùng"]) + Convert.ToDecimal(source["Định mức"]) * (decimal)product["Thiếu"];
                }
            }

            int missing = 0;
            if (total.Columns.Contains("Còn thiếu sau PO"))
            {
                foreach (DataRow r in total.Rows)
                {
                    decimal coming = total.Columns.Contains("SL PO còn thiếu") ? Convert.ToDecimal(r["SL PO còn thiếu"]) : 0m;
                    decimal gap = Math.Max(0m, Convert.ToDecimal(r["Cần dùng"]) - Convert.ToDecimal(r["Khả dụng"]) - coming);
                    r["Còn thiếu sau PO"] = gap;
                    if (gap <= 0) continue;
                    if (++missing <= 15)
                        text.AppendLine("• " + r["Mã linh kiện"] + " (" + r["Loại"] + "): cần " + F(r["Cần dùng"]) + ", khả dụng " + F(r["Khả dụng"]) +
                            (total.Columns.Contains("SL PO còn thiếu") ? ", PO chưa về " + F(coming) : "") + ", còn thiếu " + F(gap));
                }
                if (total.Rows.Count > 0) total.DefaultView.Sort = "[Còn thiếu sau PO] DESC";
                total = total.DefaultView.ToTable();
            }
            text.AppendLine("Linh kiện cấp 1 cho phần thiếu: " + total.Rows.Count + " mã, " + missing + " mã vẫn thiếu sau khi trừ tồn khả dụng và PO.");
            if (noBom.Count > 0) text.AppendLine("Chưa tính được (không thấy BOM, kiểm tra mã khách / mã nhà máy): " + string.Join(", ", noBom.Take(10)));
            if (shortage.Count > MaxProducts) text.AppendLine("Chỉ tính " + MaxProducts + " mã thiếu nhiều nhất.");
            if (total.Columns.Contains("SL PO còn thiếu")) text.AppendLine("PO chưa về được tính bất kể ngày hẹn, hãy kiểm tra có về kịp không.");

            return new AiReport
            {
                Title = "Linh kiện cho yêu cầu giao " + period, Table = total,
                ArgumentColumn = total.Columns.Count > 0 ? "Mã linh kiện" : null,
                ChartColumns = new string[0], ChartType = "none", Text = text.ToString().TrimEnd() + warning
            };
        }
    }
}
