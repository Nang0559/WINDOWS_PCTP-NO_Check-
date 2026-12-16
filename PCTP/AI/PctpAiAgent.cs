using Newtonsoft.Json.Linq;
using PCTP.Shared.Common;
using System;
using System.Data;
using System.Data.SqlClient;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace PCTP.AI
{
    /// <summary>"/data": Ollama viết SELECT trên schema ai (login chỉ đọc). "/code": tìm và giải thích mã nguồn.
    /// Chỉ gọi Ollama local, không bao giờ chuyển lên cloud.</summary>
    internal static class PctpAiAgent
    {
        private static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromSeconds(180) };
        private const int MaxRows = 2000;

        private static async Task<string> Ask(string system, string user, bool json)
        {
            AiSettingsStore.LoadOllama(out string endpoint, out string model);
            if (string.IsNullOrWhiteSpace(model)) throw new InvalidOperationException("Chưa chọn model (Cấu hình AI).");
            var body = new JObject
            {
                ["model"] = model, ["stream"] = false,
                ["options"] = new JObject { ["temperature"] = 0, ["num_ctx"] = 8192 },
                ["messages"] = new JArray(
                    new JObject { ["role"] = "system", ["content"] = system },
                    new JObject { ["role"] = "user", ["content"] = user })
            };
            if (json) body["format"] = "json";
            string url = (string.IsNullOrWhiteSpace(endpoint) ? "http://127.0.0.1:11434" : endpoint.TrimEnd('/')) + "/api/chat";
            using var response = await Http.PostAsync(url, new StringContent(body.ToString(), Encoding.UTF8, "application/json"));
            response.EnsureSuccessStatusCode();
            return (string)JObject.Parse(await response.Content.ReadAsStringAsync())["message"]?["content"] ?? "";
        }

        public static async Task<AiReport> DataAsync(string question)
        {
            string cs = Environment.GetEnvironmentVariable("PCTP_AI_SQL_CONNECTION");
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Chưa đặt PCTP_AI_SQL_CONNECTION.");
            using var connection = new SqlConnection(cs);
            await connection.OpenAsync();
            using (var site = new SqlCommand("EXEC sp_set_session_context N'SiteCode', @s, @read_only = 1", connection))
            {
                site.Parameters.AddWithValue("@s", AppSettingsSiteContext.Default.SiteCode);
                await site.ExecuteNonQueryAsync();
            }

            var schema = new StringBuilder();
            using (var command = new SqlCommand("SELECT v.name, c.name, TYPE_NAME(c.user_type_id) FROM sys.views v " +
                "JOIN sys.columns c ON c.object_id = v.object_id WHERE v.schema_id = SCHEMA_ID('ai') ORDER BY v.name, c.column_id", connection))
            using (var reader = await command.ExecuteReaderAsync())
                while (await reader.ReadAsync())
                    schema.AppendLine("ai." + reader[0] + "." + reader[1] + " " + reader[2]);
            if (schema.Length == 0) throw new InvalidOperationException("Không thấy view nào trong schema ai.");

            JObject plan = JObject.Parse(await Ask(
                "Viết đúng một câu SELECT T-SQL chỉ dùng các view dưới đây. Hôm nay " + DateTime.Today.ToString("yyyy-MM-dd") +
                ". Trả JSON: {\"sql\":\"\",\"title\":\"\",\"chart\":\"bar|line|pie|stacked|area|none\"}. " +
                "Cột đầu là nhãn, các cột sau là số. Nếu dữ liệu không đủ để trả lời thì sql rỗng.\n" + schema, question, true));
            string sql = ((string)plan["sql"] ?? "").Trim().TrimEnd(';');
            if (sql.Length == 0) throw new InvalidOperationException("Các view hiện có không đủ dữ liệu cho câu hỏi này.");
            // Lớp chặn phụ; lớp chính là quyền của login chỉ đọc.
            if (!Regex.IsMatch(sql, @"^(select|with)\b", RegexOptions.IgnoreCase) || sql.Contains(";") ||
                Regex.IsMatch(sql, @"\b(insert|update|delete|merge|drop|alter|create|exec|execute|into|grant|openrowset|opendatasource)\b", RegexOptions.IgnoreCase))
                throw new InvalidOperationException("Câu lệnh AI sinh ra bị từ chối:\r\n" + sql);

            var table = new DataTable();
            using (var command = new SqlCommand(sql, connection) { CommandTimeout = 30 })
            using (var reader = await command.ExecuteReaderAsync())
            {
                for (int i = 0; i < reader.FieldCount; i++)
                {
                    string name = reader.GetName(i);
                    if (name.Length == 0 || table.Columns.Contains(name)) name = "Cot" + (i + 1);
                    table.Columns.Add(name, reader.GetFieldType(i));
                }
                var values = new object[reader.FieldCount];
                while (table.Rows.Count < MaxRows && await reader.ReadAsync())
                {
                    reader.GetValues(values);
                    table.Rows.Add(values);
                }
            }

            Type[] numeric = { typeof(int), typeof(long), typeof(short), typeof(decimal), typeof(double), typeof(float) };
            string chart = (string)plan["chart"] ?? "bar";
            return new AiReport
            {
                Title = (string)plan["title"] ?? "Dữ liệu PCTP",
                Table = table,
                ChartType = chart,
                ArgumentColumn = table.Columns[0].ColumnName,
                ChartColumns = chart == "none" ? new string[0] : table.Columns.Cast<DataColumn>().Skip(1)
                    .Where(c => numeric.Contains(c.DataType)).Select(c => c.ColumnName).ToArray(),
                Text = table.Rows.Count + " dòng" + (table.Rows.Count == MaxRows ? " (đã cắt bớt)" : "") +
                    ".\r\nSQL đã chạy (hãy kiểm tra):\r\n" + sql
            };
        }

        public static async Task<string> CodeAsync(string question)
        {
            string root = Environment.GetEnvironmentVariable("PCTP_AI_SOURCE_DIR");
            if (!Directory.Exists(root)) throw new InvalidOperationException("Chưa đặt PCTP_AI_SOURCE_DIR.");
            string keys = await Ask("Liệt kê tối đa 6 từ khóa (tên class, bảng, nghiệp vụ; tiếng Anh và tiếng Việt không dấu) " +
                "để tìm trong mã nguồn C#/SQL của phần mềm kho. Chỉ trả các từ, cách nhau bằng dấu phẩy.", question, false);
            string[] terms = keys.Split(',', '\n').Select(x => x.Trim()).Where(x => x.Length > 2).Take(6).ToArray();

            var best = Directory.EnumerateFiles(root, "*.*", SearchOption.AllDirectories)
                .Where(p => (p.EndsWith(".cs") || p.EndsWith(".sql")) && !p.EndsWith(".Designer.cs") &&
                    !Regex.IsMatch(p, @"[\\/](bin|obj[^\\/]*|\.git|Rollback|Tests?|PCTP\.QC\.Tests)[\\/]"))
                .Select(p => new { Path = p, Text = File.ReadAllText(p) })
                .Select(f => new
                {
                    f.Path, f.Text,
                    Score = terms.Sum(t => (f.Path.Contains(t, StringComparison.OrdinalIgnoreCase) ? 20 : 0) +
                        Math.Min(10, Regex.Matches(f.Text, Regex.Escape(t), RegexOptions.IgnoreCase).Count))
                })
                .Where(f => f.Score > 0).OrderByDescending(f => f.Score).Take(4).ToList();
            if (best.Count == 0) return "Không tìm thấy mã liên quan.";

            var context = new StringBuilder();
            foreach (var f in best)
            {
                int hit = terms.Select(t => f.Text.IndexOf(t, StringComparison.OrdinalIgnoreCase)).Where(i => i >= 0).DefaultIfEmpty(0).Min();
                int start = Math.Max(0, hit - 500);
                context.AppendLine("=== " + Path.GetRelativePath(root, f.Path));
                context.AppendLine(f.Text.Substring(start, Math.Min(3000, f.Text.Length - start)));
            }
            return await Ask("Trả lời tiếng Việt, ngắn gọn, mỗi bước một dòng, ghi tên file nguồn. " +
                "Chỉ dựa vào mã dưới đây, thiếu thì nói chưa thấy.\n" + context, question, false);
        }
    }
}
