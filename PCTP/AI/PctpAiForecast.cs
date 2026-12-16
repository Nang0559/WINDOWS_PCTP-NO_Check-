using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    /// <summary>Đọc kết quả dự báo tiêu hao (migration 339). Việc học chạy trong SQL.</summary>
    internal static class PctpAiForecast
    {
        /// <summary>Nhận câu tự nhiên: "bao giờ hết mã X", "X còn dùng được mấy ngày", "mã nào sắp hết".</summary>
        public static bool TryParseQuestion(string question, out string partNo)
        {
            partNo = "";
            if (string.IsNullOrWhiteSpace(question) || question.StartsWith("/")) return false;
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            // Câu về hạn dùng, giao hàng, PO, LOT thuộc phần khác.
            if (Regex.IsMatch(q, " (het han|giao|po|lot|don hang) ")) return false;
            if (Regex.IsMatch(q, " (ma|linh kien|vat tu) (nao )?sap het ")) return true;
            if (!Regex.IsMatch(q, " (bao gio|khi nao|bao lau)( thi| se| nua)?( bi)? het | (bao gio|khi nao) .* het | con (du )?(dung )?(duoc )?(may|bao nhieu) ngay ")) return false;
            // Mã hàng: chuỗi không dấu có ít nhất một chữ số, dài từ 4 ký tự.
            partNo = Regex.Matches(question, @"[A-Za-z0-9][A-Za-z0-9\-_./]{3,}").Cast<Match>()
                .Select(m => m.Value.TrimEnd('.', '/', '-')).FirstOrDefault(v => v.Any(char.IsDigit)) ?? "";
            return partNo.Length > 0;
        }

        /// <param name="partNo">Rỗng = 20 mã sắp hết nhất.</param>
        /// <param name="refresh">Chạy dự báo ngay (bình thường do SQL Agent chạy hằng đêm).</param>
        public static string Run(string partNo, bool refresh)
        {
            UserSession session = UserSession.Current;
            if (session == null || !session.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW"))
                throw new UnauthorizedAccessException("Bạn cần quyền WAREHOUSE.STOCK_VIEW/VIEW.");
            string site = AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(site) || !session.CanWorkInSite(site) ||
                !session.HasDataScope("WAREHOUSE.STOCK_VIEW", "SITE", site, site))
                throw new UnauthorizedAccessException("Tài khoản không có phạm vi dữ liệu kho tại Site đang chọn.");
            PctpAiScope.DemandWholeSite("WAREHOUSE.STOCK_VIEW", site);

            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");

            using (var connection = new SqlConnection(cs))
            {
                connection.Open();
                if (refresh)
                {
                    using (var run = new SqlCommand("MES.usp_FVN_AI_ForecastRun", connection))
                    {
                        run.CommandType = CommandType.StoredProcedure;
                        run.CommandTimeout = 300;
                        run.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                        run.ExecuteNonQuery();
                    }
                }

                using (var command = new SqlCommand(@"SET LOCK_TIMEOUT 5000;
SELECT TOP 20 PartNo, Method, DailyRate, AvailableQty, DaysLeft, ErrorPct, LiveErrorPct, LiveDays, LastForecastDate
FROM MES.vw_FVN_AiForecastAdvice
WHERE SiteCode = @site AND ((@part = N'' AND DaysLeft IS NOT NULL) OR PartNo = @part)
ORDER BY DaysLeft", connection))
                {
                    command.CommandTimeout = 45;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    command.Parameters.Add("@part", SqlDbType.NVarChar, 100).Value = (partNo ?? "").Trim();

                    var text = new StringBuilder();
                    DateTime oldest = DateTime.MaxValue;
                    using (var reader = command.ExecuteReader())
                    {
                        while (reader.Read())
                        {
                            DateTime last = reader.GetDateTime(8);
                            if (last < oldest) oldest = last;
                            text.Append(reader.GetString(0))
                                .Append(": còn khoảng ").Append(Number(reader, 4)).Append(" ngày (tồn ")
                                .Append(Number(reader, 3)).Append(", dùng ").Append(Number(reader, 2))
                                .Append("/ngày, cách ").Append(reader.GetString(1))
                                .Append(", sai số 7 ngày (dựng lại) ").Append(Number(reader, 5)).Append('%');
                            if (reader.GetInt32(7) > 0)
                                text.Append(", sai số 7 ngày thực tế ").Append(Number(reader, 6))
                                    .Append("% / ").Append(reader.GetInt32(7)).Append(" lần chấm");
                            text.AppendLine(")");
                        }
                    }

                    if (text.Length == 0)
                        return "Chưa đủ dữ liệu để dự báo" + (string.IsNullOrEmpty(partNo) ? "" : " cho mã " + partNo) + " (cần ≥10 ngày có xuất, lịch sử trên 28 ngày). " +
                               "Nếu chưa chạy lần nào, gõ: cập nhật dự báo";
                    if (oldest < DateTime.UtcNow.AddHours(7).Date)
                        text.AppendLine("Lưu ý: dự báo cũ từ " + oldest.ToString("dd/MM") + ", gõ: cập nhật dự báo");
                    return text.ToString().TrimEnd();
                }
            }
        }

        private static string Number(IDataRecord row, int index) =>
            row.IsDBNull(index) ? "?" : Convert.ToDecimal(row[index]).ToString("#,##0.#");
    }
}
