using System;
using System.Configuration;
using System.Data;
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

        public static string FindApproved(string question)
        {
            string normalized = PctpAiGuides.Normalize(question);
            if (string.IsNullOrWhiteSpace(normalized)) return null;
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) return null;
            using (var connection = new SqlConnection(cs))
            using (var command = new SqlCommand("MES.usp_FVN_AI_UnansweredQuestion_FindApproved", connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 8;
                command.Parameters.Add("@NormalizedQuestion", SqlDbType.NVarChar, 1000).Value = normalized;
                connection.Open();
                return Convert.ToString(command.ExecuteScalar());
            }
        }

        public static DataTable ListOpen()
        {
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var table = new DataTable();
            using (var connection = new SqlConnection(cs))
            using (var command = new SqlCommand("MES.usp_FVN_AI_UnansweredQuestion_List", connection))
            using (var adapter = new SqlDataAdapter(command))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 15;
                command.Parameters.Add("@Status", SqlDbType.VarChar, 16).Value = "OPEN";
                command.Parameters.Add("@Top", SqlDbType.Int).Value = 300;
                adapter.Fill(table);
            }
            return table;
        }

        public static void Approve(string question, string answer)
        {
            string normalized = PctpAiGuides.Normalize(question);
            string reviewer = UserSession.Current?.UserName;
            if (string.IsNullOrWhiteSpace(normalized) || string.IsNullOrWhiteSpace(answer))
                throw new ArgumentException("Câu hỏi và câu trả lời không được rỗng.");
            if (string.IsNullOrWhiteSpace(reviewer))
                throw new UnauthorizedAccessException("Không xác định được tài khoản duyệt.");
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            using (var connection = new SqlConnection(cs))
            using (var command = new SqlCommand("MES.usp_FVN_AI_UnansweredQuestion_Approve", connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 15;
                command.Parameters.Add("@NormalizedQuestion", SqlDbType.NVarChar, 1000).Value = normalized;
                command.Parameters.Add("@ApprovedAnswer", SqlDbType.NVarChar, -1).Value = answer.Trim();
                command.Parameters.Add("@ReviewedBy", SqlDbType.NVarChar, 128).Value = reviewer;
                connection.Open();
                command.ExecuteNonQuery();
            }
        }

        public static void Defer(string question)
        {
            string normalized = PctpAiGuides.Normalize(question);
            string reviewer = UserSession.Current?.UserName;
            if (string.IsNullOrWhiteSpace(normalized) || string.IsNullOrWhiteSpace(reviewer))
                throw new InvalidOperationException("Thiếu câu hỏi hoặc tài khoản duyệt.");
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            using (var connection = new SqlConnection(cs))
            using (var command = new SqlCommand("MES.usp_FVN_AI_UnansweredQuestion_Defer", connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 15;
                command.Parameters.Add("@NormalizedQuestion", SqlDbType.NVarChar, 1000).Value = normalized;
                command.Parameters.Add("@ReviewedBy", SqlDbType.NVarChar, 128).Value = reviewer;
                connection.Open();
                command.ExecuteNonQuery();
            }
        }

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
