using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Diagnostics;
using PCTP.Security;
using PCTP.Shared.Common;

namespace PCTP.AI
{
    /// <summary>
    /// Ghi nhận tập trung những câu hỏi PCTP AI chưa xử lý được.
    /// Không lưu câu trả lời do model tự đoán; chỉ lưu câu hỏi thất bại/chưa có công cụ.
    /// </summary>
    internal static class PctpAiQuestionBacklog
    {
        public static void Record(string question, string sourceCode, string error = null)
        {
            try
            {
                string normalized = PctpAiGuides.Normalize(question);
                if (string.IsNullOrWhiteSpace(normalized)) return;
                if (normalized.Length > 1000) normalized = normalized.Substring(0, 1000);

                string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
                if (string.IsNullOrWhiteSpace(cs))
                    throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");

                UserSession user = UserSession.Current;
                string site = AppSettingsSiteContext.Default.SiteCode;
                using (var connection = new SqlConnection(cs))
                using (var command = new SqlCommand("MES.usp_FVN_AI_UnansweredQuestion_Record", connection))
                {
                    command.CommandType = CommandType.StoredProcedure;
                    command.CommandTimeout = 10;
                    command.Parameters.Add("@NormalizedQuestion", SqlDbType.NVarChar, 1000).Value = normalized;
                    command.Parameters.Add("@SampleQuestion", SqlDbType.NVarChar, 2000).Value =
                        (object)((question ?? string.Empty).Length > 2000 ? question.Substring(0, 2000) : question) ?? DBNull.Value;
                    command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value =
                        string.IsNullOrWhiteSpace(site) ? (object)DBNull.Value : site;
                    command.Parameters.Add("@AskedBy", SqlDbType.NVarChar, 128).Value =
                        string.IsNullOrWhiteSpace(user?.UserName) ? (object)DBNull.Value : user.UserName;
                    command.Parameters.Add("@SourceCode", SqlDbType.VarChar, 40).Value =
                        string.IsNullOrWhiteSpace(sourceCode) ? "UNKNOWN" : sourceCode;
                    command.Parameters.Add("@LastError", SqlDbType.NVarChar, 1000).Value =
                        string.IsNullOrWhiteSpace(error) ? (object)DBNull.Value :
                        (error.Length > 1000 ? error.Substring(0, 1000) : error);
                    connection.Open();
                    command.ExecuteNonQuery();
                }
            }
            catch (Exception ex)
            {
                // Backlog failure must never block the user's AI conversation.
                Trace.TraceWarning("PCTP AI unanswered-question backlog could not be written: " + ex.Message);
            }
        }
    }
}
