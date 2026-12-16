using Newtonsoft.Json.Linq;
using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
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
    /// <summary>"/data": Ollama viết SELECT trên FVN_PCTP (login chỉ đọc). "/code": tìm và giải thích mã nguồn.
    /// Chỉ gọi Ollama local, không bao giờ chuyển lên cloud.</summary>
    internal static class PctpAiAgent
    {
        private static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromSeconds(180) };
        private const int MaxRows = 2000;

        // Từ nghiệp vụ tiếng Việt (không dấu) -> một phần tên bảng/view.
        private static readonly Dictionary<string, string[]> Glossary = new Dictionary<string, string[]>
        {
            ["po"] = new[] { "PurchaseOrder", "ComponentPurchaseOrder" },
            ["nha cung cap"] = new[] { "Supplier" }, ["ncc"] = new[] { "Supplier" },
            ["linh kien"] = new[] { "Component" },
            ["ton"] = new[] { "Stock" }, ["thanh pham"] = new[] { "STOCKTP", "Fg" },
            ["giao hang"] = new[] { "Delivery" }, ["san xuat"] = new[] { "Production" },
            ["lot"] = new[] { "Lot" }, ["qc"] = new[] { "Inspection", "Quality" }, ["loi"] = new[] { "Defect", "NG" }
        };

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

        /// <summary>Model chỉ chọn mã công cụ; không chạy gì. Trả câu lệnh mẫu để người dùng tự gửi.</summary>
        public static async Task<string> SuggestToolAsync(string question)
        {
            string answer = await Ask("Chọn một mã công cụ phù hợp nhất với câu hỏi, không có thì để rỗng. " +
                "Chỉ trả JSON {\"tool\":\"\"}.\n" + PctpAiToolCatalog.ForModel(), question, true);
            return PctpAiToolCatalog.CommandFor((string)JObject.Parse(answer)["tool"]);
        }

        public static async Task<AiReport> DataAsync(string question)
        {
            // Câu viết sẵn: theo quyền của module. SQL tự do đọc được mọi bảng nên chỉ dành cho quản trị.
            var known = PctpAiQueries.Find(question);
            string permission = known?.Permission ?? "ADMIN.USER_MANAGEMENT";
            if (UserSession.Current == null || !UserSession.Current.HasPermission(permission, "VIEW"))
                throw new InvalidOperationException("Bạn không có quyền xem dữ liệu này (cần " + permission + "/VIEW).");

            FormAiDataSettings.Load(out string cs, out _);
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Chưa cấu hình SQL. Bấm nút Cấu hình SQL.");
            using var connection = new SqlConnection(cs);
            await connection.OpenAsync();
            JObject plan = null;
            string sql = "";
            if (known != null)
            {
                sql = known.Sql;
                plan = new JObject { ["title"] = known.Title, ["chart"] = known.Chart };
            }
            else
            {
            // Đọc cấu trúc thật của DB (chỉ những đối tượng login này được SELECT).
            var objects = new Dictionary<string, List<string>>();
            using (var command = new SqlCommand("SET LOCK_TIMEOUT 5000; " +
                "SELECT s.name + '.' + o.name, c.name, TYPE_NAME(c.user_type_id) FROM sys.objects o " +
                "JOIN sys.schemas s ON s.schema_id = o.schema_id JOIN sys.columns c ON c.object_id = o.object_id " +
                "WHERE o.type IN ('U','V') AND s.name <> 'SEC' " +
                "AND HAS_PERMS_BY_NAME(QUOTENAME(s.name) + '.' + QUOTENAME(o.name), 'OBJECT', 'SELECT') = 1 " +
                "ORDER BY 1, c.column_id", connection))
            using (var reader = await command.ExecuteReaderAsync())
                while (await reader.ReadAsync())
                {
                    string name = reader.GetString(0);
                    if (!objects.TryGetValue(name, out var columns)) objects[name] = columns = new List<string>();
                    columns.Add(reader.GetString(1) + " " + reader.GetValue(2));
                }

            if (objects.Count == 0)
                throw new InvalidOperationException("User SQL này chưa được quyền đọc bảng nào. Hãy chạy ai-readonly-setup.sql trên đúng database.");

            string keys = await Ask("Liệt kê tối đa 8 từ khóa tiếng Anh hoặc tiếng Việt không dấu có thể nằm trong tên bảng/cột " +
                "của hệ thống kho (vd STOCK, LOT, Delivery, Component, PurchaseOrder, Production, NhapKho, XuatKho). " +
                "Chỉ trả các từ, cách nhau bằng dấu phẩy.", question, false);
            // Từ điển cố định đi trước, từ khóa của model chỉ bổ sung.
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            string[] terms = Glossary.Where(g => q.Contains(" " + g.Key + " ")).SelectMany(g => g.Value)
                .Concat(Regex.Matches(keys, @"[A-Za-z_]{3,}").Cast<Match>().Select(m => m.Value).Take(8))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            var schema = new StringBuilder();
            foreach (var item in objects
                .Select(o => new
                {
                    o.Key, o.Value,
                    Score = terms.Sum(t => (o.Key.Contains(t, StringComparison.OrdinalIgnoreCase) ? 10 : 0) +
                        o.Value.Count(c => c.Contains(t, StringComparison.OrdinalIgnoreCase)))
                })
                .Where(o => o.Score > 0)
                .OrderByDescending(o => o.Score).ThenByDescending(o => o.Key.Contains(".v", StringComparison.OrdinalIgnoreCase))
                .Take(12))
            {
                string line = item.Key + "(" + string.Join(", ", item.Value.Take(40)) + ")";
                if (schema.Length + line.Length > 9000) break;
                schema.AppendLine(line);
            }
            if (schema.Length == 0) throw new InvalidOperationException("Không tìm thấy bảng phù hợp trong " + objects.Count + " bảng/view. Từ khóa đã thử: " + string.Join(", ", terms));

            string prompt = "Viết đúng một câu SELECT T-SQL chỉ dùng các bảng/view và cột dưới đây, ưu tiên view. Hôm nay " +
                DateTime.Today.ToString("yyyy-MM-dd") + ". Site hiện tại: '" + AppSettingsSiteContext.Default.SiteCode +
                "', bảng có cột SiteCode thì phải lọc theo nó. Trả JSON: {\"sql\":\"\",\"title\":\"\",\"chart\":\"bar|line|pie|stacked|area|none\"}. " +
                "Cột đầu là nhãn, các cột sau là số. PO linh kiện nằm ở MES.FVN_ComponentPurchaseOrder; PO đã phát hành thì Status khác DRAFT và CANCELLED. Không đủ dữ liệu thì sql rỗng.\n" + schema;
            string error = null;
            for (int attempt = 0; attempt < 2; attempt++)
            {
                plan = JObject.Parse(await Ask(prompt, error == null ? question : question + "\nCâu trước bị lỗi: " + error + "\n" + sql, true));
                sql = ((string)plan["sql"] ?? "").Trim().TrimEnd(';');
                if (sql.Length == 0) throw new InvalidOperationException("Chưa đủ dữ liệu cho câu hỏi này.");
                // Lớp chặn phụ; lớp chính là quyền của login chỉ đọc.
                if (!Regex.IsMatch(sql, @"^(select|with)\b", RegexOptions.IgnoreCase) || sql.Contains(";") ||
                    Regex.IsMatch(sql, @"\b(insert|update|delete|merge|drop|alter|create|exec|execute|into|grant|openrowset|opendatasource)\b", RegexOptions.IgnoreCase))
                    throw new InvalidOperationException("Câu lệnh AI sinh ra bị từ chối:\r\n" + sql);
                try
                {
                    // Chỉ biên dịch để bắt lỗi tên bảng/cột, chưa đọc dữ liệu.
                    using var check = new SqlCommand("EXEC sys.sp_describe_first_result_set @tsql = @q", connection);
                    check.Parameters.AddWithValue("@q", sql);
                    await check.ExecuteNonQueryAsync();
                    break;
                }
                catch (SqlException ex) when (attempt == 0) { error = ex.Message; }
            }

            }

            var table = new DataTable();
            using (var command = new SqlCommand(sql, connection) { CommandTimeout = 30 })
            {
            if (known != null) command.Parameters.AddWithValue("@site", AppSettingsSiteContext.Default.SiteCode);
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
            }

            // Kết quả dạng (nhãn, nhóm, số) thì tách mỗi nhóm một series.
            table = PctpAiStatisticsParser.Pivot(table);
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
                    ".\r\n" + (known != null ? known.Note + "\r\nSite: " + AppSettingsSiteContext.Default.SiteCode : "SQL do AI viết (hãy kiểm tra):\r\n" + sql)
            };
        }

        public static async Task<string> CodeAsync(string question)
        {
            FormAiDataSettings.Load(out _, out string root);
            if (!Directory.Exists(root)) throw new InvalidOperationException("Chưa chọn thư mục mã nguồn. Bấm nút Cấu hình SQL.");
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
