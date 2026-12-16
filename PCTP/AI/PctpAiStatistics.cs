using PCTP.Modules.MesPlanning;
using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.AI
{
    /// <summary>Báo cáo thống kê viết sẵn: SQL cố định, lọc Site + kỳ, kiểm quyền; không đi qua model.</summary>
    internal static class PctpAiStatistics
    {
        public static List<AiReport> Build(IList<AiStatRequest> requests, DateTime from, DateTime to)
        {
            var allowed = requests.Where(r => UserSession.Current != null && UserSession.Current.HasPermission(Permission(r.Kind), "VIEW")).ToList();
            if (allowed.Count == 0)
                throw new InvalidOperationException("Bạn cần quyền: " + string.Join(", ", requests.Select(r => Permission(r.Kind) + "/VIEW")) + ".");

            string site = AppSettingsSiteContext.Default.SiteCode;
            foreach (var request in allowed)
                PctpAiScope.DemandWholeSite(Permission(request.Kind), site);

            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            using var connection = new SqlConnection(cs);
            connection.Open();
            return allowed.Select(r => Build(connection, r, from, to, site)).ToList();
        }

        private static string Permission(AiStatKind kind) => kind switch
        {
            AiStatKind.Production => "MES.PRODUCTION_EXECUTION",
            AiStatKind.Quality => "REPORT.QUALITY_HISTORY",
            AiStatKind.Movement => "REPORT.STOCK_HISTORY",
            _ => "WAREHOUSE.STOCK_VIEW"
        };

        private static AiReport Build(SqlConnection connection, AiStatRequest request, DateTime from, DateTime to, string site)
        {
            AiStatKind kind = request.Kind;
            // Kỳ dài hơn 2 tháng thì gộp theo tháng. {0} là cột thời gian theo giờ địa phương.
            string bucket = request.Bucket == "month" || (request.Bucket == null && (to - from).TotalDays > 62) ? "CONVERT(char(7), {0}, 120)" : "CONVERT(char(10), {0}, 120)";
            string period = from.ToString("dd/MM/yyyy") + " - " + to.ToString("dd/MM/yyyy");
            int offset = (int)TimeZoneInfo.Local.GetUtcOffset(DateTime.Now).TotalMinutes;

            string title, sql, chart = "bar", note;
            string[] percent = new string[0];
            switch (kind)
            {
                case AiStatKind.Production:
                    title = "Sản lượng kế hoạch và hoàn thành";
                    string day = string.Format(bucket, "ProductionDate");
                    sql = "SELECT " + day + @" AS [Kỳ], SUM(PlannedQty) AS [Kế hoạch], SUM(CompletedQty) AS [Hoàn thành],
    CAST(100.0 * SUM(CompletedQty) / NULLIF(SUM(PlannedQty), 0) AS decimal(9,1)) AS [Tỷ lệ %]
FROM MES.FVN_ProductionOrder
WHERE SiteCode = @site AND Status <> 'CANCELLED' AND ProductionDate >= @from AND ProductionDate < @next
GROUP BY " + day + " ORDER BY 1";
                    percent = new[] { "Tỷ lệ %" };
                    note = "Theo ngày sản xuất của lệnh (không gồm lệnh hủy). Số lượng cộng gộp mọi mã, mọi ĐVT.";
                    break;
                case AiStatKind.Movement:
                    title = "Số giao dịch kho theo loại";
                    string at = string.Format(bucket, "DATEADD(MINUTE, @offset, TransactionAtUtc)");
                    sql = "SELECT " + at + @" AS [Kỳ], CAST(MovementType AS nvarchar(20)) AS [Loại], COUNT(*) AS [Số giao dịch]
FROM MES.FVN_InventoryTransaction
WHERE SiteCode = @site AND TransactionAtUtc >= DATEADD(MINUTE, -@offset, CAST(@from AS datetime2))
    AND TransactionAtUtc < DATEADD(MINUTE, -@offset, CAST(@next AS datetime2))
GROUP BY " + at + ", MovementType ORDER BY 1";
                    chart = "stacked";
                    note = "Đếm số giao dịch trong sổ kho, không cộng số lượng vì khác ĐVT.";
                    break;
                case AiStatKind.StockAge:
                    title = "Tuổi tồn kho theo số LOT";
                    sql = @"SELECT x.Nhom AS [Tuổi tồn], COUNT(*) AS [Số LOT]
FROM (SELECT CASE WHEN d <= 30 THEN N'0-30 ngày' WHEN d <= 90 THEN N'31-90 ngày'
                  WHEN d <= 180 THEN N'91-180 ngày' ELSE N'Trên 180 ngày' END AS Nhom, d
      FROM (SELECT DATEDIFF(DAY, FifoAtUtc, SYSUTCDATETIME()) AS d
            FROM MES.vw_FVN_InventoryLotBalance WHERE SiteCode = @site AND OnHandQty > 0) a) x
GROUP BY x.Nhom ORDER BY MIN(x.d)";
                    chart = "donut";
                    period = "hiện tại";
                    note = "Tồn tại thời điểm hỏi, không lọc theo kỳ.";
                    break;
                case AiStatKind.Quality:
                    title = "Kết quả kiểm tra QC";
                    string checkedAt = string.Format(bucket, "CheckedAt");
                    sql = "SELECT " + checkedAt + @" AS [Kỳ], SUM(CASE WHEN FinalResult = 'PASS' THEN 1 ELSE 0 END) AS [Đạt],
    SUM(CASE WHEN FinalResult = 'FAIL' THEN 1 ELSE 0 END) AS [Không đạt],
    CAST(100.0 * SUM(CASE WHEN FinalResult = 'FAIL' THEN 1 ELSE 0 END) / COUNT(*) AS decimal(9,1)) AS [Tỷ lệ lỗi %]
FROM dbo.FVN_InspectionLog
WHERE SiteCode = @site AND CheckedAt >= @from AND CheckedAt < @next
GROUP BY " + checkedAt + " ORDER BY 1";
                    percent = new[] { "Tỷ lệ lỗi %" };
                    note = "Đếm theo dòng nhật ký kiểm tra (FVN_InspectionLog).";
                    break;
                default:
                    title = "Độ khớp các đợt kiểm kê";
                    sql = @"SELECT h.StocktakeNo AS [Đợt], COUNT(l.StocktakeLineId) AS [Số dòng], COUNT(l.CountedQty) AS [Đã đếm],
    SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty <> 0 THEN 1 ELSE 0 END) AS [Lệch],
    CAST(100.0 * SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty = 0 THEN 1 ELSE 0 END)
        / NULLIF(COUNT(l.CountedQty), 0) AS decimal(9,1)) AS [Khớp %]
FROM MES.FVN_StocktakeHeader h
JOIN MES.FVN_StocktakeLine l ON l.StocktakeId = h.StocktakeId
WHERE h.SiteCode = @site AND h.Status <> 'CANCELLED'
    AND h.SnapshotAtUtc >= DATEADD(MINUTE, -@offset, CAST(@from AS datetime2))
    AND h.SnapshotAtUtc < DATEADD(MINUTE, -@offset, CAST(@next AS datetime2))
GROUP BY h.StocktakeNo, h.SnapshotAtUtc ORDER BY h.SnapshotAtUtc";
                    percent = new[] { "Khớp %" };
                    note = "Mỗi đợt kiểm kê một cột, không gồm đợt đã hủy.";
                    break;
            }

            var table = new DataTable();
            using (var command = new SqlCommand(sql, connection) { CommandTimeout = 30 })
            {
                command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                command.Parameters.Add("@from", SqlDbType.Date).Value = from;
                command.Parameters.Add("@next", SqlDbType.Date).Value = to.AddDays(1);
                command.Parameters.AddWithValue("@offset", offset);
                using var reader = command.ExecuteReader();
                table.Load(reader);
            }
            if (kind == AiStatKind.Movement) table = PctpAiStatisticsParser.Pivot(table);

            var report = new AiReport
            {
                Title = title + " (" + period + ")",
                Table = table,
                ArgumentColumn = table.Columns[0].ColumnName,
                ChartColumns = table.Columns.Cast<DataColumn>().Skip(1).Select(c => c.ColumnName).ToArray(),
                PercentColumns = percent,
                ChartType = request.Chart ?? chart,
                // Gộp theo ngày cho cả năm vẫn phải vẽ đủ.
                MaxChartRows = 366,
                Kpis = Kpis(kind, table)
            };
            report.Text = report.Title + ": " + (table.Rows.Count == 0
                ? "không có dữ liệu."
                : string.Join("; ", report.Kpis.Select(k => k.Key + " " + k.Value)) + ".") + Environment.NewLine + note +
                Environment.NewLine + "Site: " + site;
            return report;
        }

        private static List<KeyValuePair<string, string>> Kpis(AiStatKind kind, DataTable table)
        {
            decimal Sum(string column) => table.Rows.Cast<DataRow>().Where(r => !r.IsNull(column)).Sum(r => Convert.ToDecimal(r[column]));
            string N(decimal value) => value.ToString("#,##0.##");
            string Rate(decimal part, decimal total) => total == 0 ? "-" : (100m * part / total).ToString("0.#") + "%";
            KeyValuePair<string, string> K(string label, string value) => new KeyValuePair<string, string>(label, value);

            var list = new List<KeyValuePair<string, string>>();
            if (table.Rows.Count == 0) return list;
            switch (kind)
            {
                case AiStatKind.Production:
                    list.Add(K("Kế hoạch", N(Sum("Kế hoạch"))));
                    list.Add(K("Hoàn thành", N(Sum("Hoàn thành"))));
                    list.Add(K("Đạt kế hoạch", Rate(Sum("Hoàn thành"), Sum("Kế hoạch"))));
                    break;
                case AiStatKind.Quality:
                    list.Add(K("Lượt kiểm", N(Sum("Đạt") + Sum("Không đạt"))));
                    list.Add(K("Không đạt", N(Sum("Không đạt"))));
                    break;
                case AiStatKind.Stocktake:
                    list.Add(K("Số đợt", N(table.Rows.Count)));
                    list.Add(K("Dòng lệch", N(Sum("Lệch"))));
                    list.Add(K("Khớp", Rate(Sum("Đã đếm") - Sum("Lệch"), Sum("Đã đếm"))));
                    break;
                default:
                    foreach (DataColumn column in table.Columns.Cast<DataColumn>().Skip(1))
                        list.Add(K(column.ColumnName, N(Sum(column.ColumnName))));
                    break;
            }
            return list;
        }
    }
}
