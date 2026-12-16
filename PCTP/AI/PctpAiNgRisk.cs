using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;

namespace PCTP.AI
{
    /// <summary>Rủi ro NG theo tỷ lệ NG thực tế của LOT sản xuất; không tự coi thiếu báo cáo là GOOD.</summary>
    internal static class PctpAiNgRisk
    {
        public static bool IsQuestion(string question)
        {
            if (string.IsNullOrWhiteSpace(question) || question.StartsWith("/")) return false;
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool mentionsNg = q.Contains(" ng ") || q.Contains(" loi ") || q.Contains(" loi hong ");
            bool asksRisk = q.Contains(" rui ro ") || q.Contains(" nguy co ") ||
                            q.Contains(" ty le ") || q.Contains(" du bao ") || q.Contains(" bat thuong ");
            return mentionsNg && asksRisk;
        }

        public static AiReport Find()
        {
            var session = UserSession.Current;
            if (session == null || !session.HasPermission("MES.PRODUCTION_EXECUTION", "VIEW"))
                throw new UnauthorizedAccessException("Bạn cần quyền MES.PRODUCTION_EXECUTION/VIEW để xem rủi ro NG.");
            string site = AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(site) || !session.CanWorkInSite(site) ||
                !session.HasDataScope("MES.PRODUCTION_EXECUTION", "SITE", site, site))
                throw new UnauthorizedAccessException("Tài khoản không có phạm vi dữ liệu sản xuất tại Site đang chọn.");
            PctpAiScope.DemandWholeSite("MES.PRODUCTION_EXECUTION", site);

            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var table = new DataTable();
            using (var connection = new SqlConnection(cs))
            {
                connection.Open();
                ExecuteSiteProcedure(connection, "MES.usp_FVN_AI_NgRisk_Generate", site);
                ExecuteSiteProcedure(connection, "MES.usp_FVN_AI_NgRisk_Score", site);
                using (var command = new SqlCommand(@"
SELECT PartNo,ProductionDate,PlannedQty,PlanLineCount,SampleLots,
       HistoricalNgQty,HistoricalInspectedQty,HistoricalNgRate,
       RuleRiskProbability,RiskBand,LastActualAtUtc
FROM MES.vw_FVN_AiNgRiskFeatures7d
WHERE SiteCode=@site
ORDER BY CASE WHEN SampleLots<5 THEN 2
              WHEN HistoricalNgRate>=0.05 THEN 0
              WHEN HistoricalNgRate>=0.02 THEN 1 ELSE 3 END,
         HistoricalNgRate DESC,ProductionDate,PartNo;", connection))
                {
                    command.CommandTimeout = 30;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    using (var adapter = new SqlDataAdapter(command)) adapter.Fill(table);
                }
            }

            var text = new StringBuilder();
            text.AppendLine("Rủi ro NG theo kế hoạch sản xuất 7 ngày – Site " + site + ".");
            text.AppendLine("Baseline tính từ LOT sản xuất đã hoàn tất trong 180 ngày; cần tối thiểu 5 LOT để đưa ra tỷ lệ.");
            foreach (DataRow row in table.Rows.Cast<DataRow>().Take(20))
            {
                text.Append("• ").Append(row["PartNo"]).Append(" ngày ")
                    .Append(Convert.ToDateTime(row["ProductionDate"]).ToString("dd/MM"))
                    .Append(": kế hoạch ").Append(Number(row["PlannedQty"]))
                    .Append(", mẫu ").Append(row["SampleLots"]).Append(" LOT, NG thực tế ")
                    .Append(Number(row["HistoricalNgQty"])).Append("/")
                    .Append(Number(row["HistoricalInspectedQty"]));
                if (row["RuleRiskProbability"] == DBNull.Value)
                    text.Append(", chưa đủ lịch sử QC để tính rủi ro");
                else
                    text.Append(", tỷ lệ NG lịch sử ")
                        .Append((Convert.ToDecimal(row["RuleRiskProbability"]) * 100m).ToString("0.00"))
                        .Append("% (").Append(row["RiskBand"]).Append(")");
                text.AppendLine(".");
            }
            text.AppendLine("Chỉ chấm kết quả sau khi lệnh sản xuất hoàn tất và có số liệu LOT; không có báo cáo NG không tự động được coi là GOOD.");
            return new AiReport
            {
                Title = "Rủi ro NG theo kế hoạch 7 ngày",
                Table = table,
                ArgumentColumn = table.Columns.Contains("PartNo") ? "PartNo" : null,
                ChartColumns = new[] { "PlannedQty", "RuleRiskProbability" },
                ChartType = "bar",
                Text = text.ToString().TrimEnd()
            };
        }

        private static void ExecuteSiteProcedure(SqlConnection connection, string name, string site)
        {
            using (var command = new SqlCommand(name, connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 45;
                command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                command.ExecuteNonQuery();
            }
        }

        private static string Number(object value) =>
            value == null || value == DBNull.Value ? "?" :
            Convert.ToDecimal(value).ToString("#,##0.###");
    }
}
