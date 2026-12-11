using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Net.Http;
using System.Text;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Gửi outbox MOVE (migration 253) tới một adapter IFS qua HTTP. Chạy bằng "PCTP.exe /ifs-outbox".
    /// Adapter phải idempotent theo header Idempotency-Key và trả JSON {"externalTransactionId":"..."}.
    /// Chưa cấu hình IfsMoveEndpointUrl thì không claim, bản ghi giữ nguyên PENDING.
    /// </summary>
    public static class ProductionOutputIfsOutboxWorker
    {
        public static int RunOnce()
        {
            string url = ConfigurationManager.AppSettings["IfsMoveEndpointUrl"];
            if (string.IsNullOrWhiteSpace(url)) return 2;
            string connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"].ConnectionString;
            Guid lease = Guid.NewGuid();
            var events = new DataTable();
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionOutput_IfsOutboxClaim", cn) { CommandType = CommandType.StoredProcedure })
            {
                // Lô nhỏ + timeout 20 giây để xử lý xong trong lease 5 phút.
                cmd.Parameters.AddWithValue("@BatchSize", 10);
                cmd.Parameters.AddWithValue("@LeaseToken", lease);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(events);
            }

            int failed = 0;
            using (var http = new HttpClient { Timeout = TimeSpan.FromSeconds(20) })
            {
                string token = ConfigurationManager.AppSettings["IfsMoveBearerToken"];
                if (!string.IsNullOrWhiteSpace(token))
                    http.DefaultRequestHeaders.Add("Authorization", "Bearer " + token);

                foreach (DataRow row in events.Rows)
                {
                    long outboxId = Convert.ToInt64(row["OutboxId"]);
                    try
                    {
                        var body = new Dictionary<string, object>();
                        foreach (string column in new[] { "EventKey", "SiteCode", "PartNo", "LotNo", "Quantity", "UomCode",
                            "FromLocationNo", "ToLocationNo", "MovementType", "InventoryTransactionId" })
                            body[column] = row[column];

                        using (var request = new HttpRequestMessage(HttpMethod.Post, url))
                        {
                            request.Headers.Add("Idempotency-Key", Convert.ToString(row["EventKey"]));
                            request.Content = new StringContent(JsonConvert.SerializeObject(body), Encoding.UTF8, "application/json");
                            using (var response = http.SendAsync(request).GetAwaiter().GetResult())
                            {
                                string text = response.Content.ReadAsStringAsync().GetAwaiter().GetResult();
                                if (!response.IsSuccessStatusCode)
                                    throw new InvalidOperationException("HTTP " + (int)response.StatusCode + ": " + text);
                                string externalId = (string)JObject.Parse(text)["externalTransactionId"];
                                if (string.IsNullOrWhiteSpace(externalId))
                                    throw new InvalidOperationException("Adapter không trả externalTransactionId.");
                                Execute(connectionString, "MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge",
                                    new SqlParameter("@OutboxId", outboxId), new SqlParameter("@LeaseToken", lease),
                                    new SqlParameter("@ExternalTransactionId", externalId), new SqlParameter("@AckPayload", text));
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        failed++;
                        Execute(connectionString, "MES.usp_FVN_ProductionOutput_IfsOutboxFail",
                            new SqlParameter("@OutboxId", outboxId), new SqlParameter("@LeaseToken", lease),
                            new SqlParameter("@ErrorMessage", SqlDbType.NVarChar, 2000) { Value = ex.Message });
                    }
                }
            }
            return failed == 0 ? 0 : 1;
        }

        private static void Execute(string connectionString, string procedure, params SqlParameter[] parameters)
        {
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.AddRange(parameters);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }
}
