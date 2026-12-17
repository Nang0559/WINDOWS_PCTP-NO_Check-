using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;

namespace PCTP.AI
{
    internal static class PctpAiDataCheck
    {
        internal sealed class Result
        {
            public List<AiFinding> Findings = new List<AiFinding>();
            public List<string> Skipped = new List<string>();
        }

        // Chỉ truy vấn bảng canonical MES đã được migration tạo; không phụ thuộc view tùy chọn.
        private const string BalanceSql = @"
SELECT TOP 200 PartNo, CONVERT(nvarchar(100), LocationNo),
       CAST(OnHandQty AS decimal(19,6)), CAST(ReservedQty AS decimal(19,6))
FROM MES.FVN_InventoryBalance
WHERE SiteCode = @site AND (OnHandQty < 0 OR ReservedQty < 0 OR ReservedQty > OnHandQty)
ORDER BY PartNo, LocationNo";

        public static Result Run(PctpAiLearning learning)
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

            var result = new Result();
            using (var connection = new SqlConnection(cs))
            {
                connection.Open();
                try
                {
                    using (var command = new SqlCommand("SET LOCK_TIMEOUT 5000; " + BalanceSql, connection))
                    {
                        command.CommandTimeout = 30;
                        command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                        using (var reader = command.ExecuteReader())
                        {
                            while (reader.Read())
                            {
                                string part = Convert.ToString(reader[0]);
                                string location = Convert.ToString(reader[1]);
                                decimal onHand = Convert.ToDecimal(reader[2]);
                                decimal reserved = Convert.ToDecimal(reader[3]);
                                result.Findings.Add(new AiFinding
                                {
                                    Key = "BALANCE|" + site + "|" + part + "|" + location + "|" +
                                          onHand.ToString(CultureInfo.InvariantCulture) + "|" +
                                          reserved.ToString(CultureInfo.InvariantCulture),
                                    Rule = "Tồn âm hoặc giữ chỗ vượt tồn",
                                    PartNo = part,
                                    Detail = location + ": tồn " + onHand.ToString("#,##0.##") +
                                             ", giữ chỗ " + reserved.ToString("#,##0.##")
                                });
                            }
                        }
                    }
                }
                catch (SqlException ex)
                {
                    result.Skipped.Add("Đối soát tồn kho: " + ex.Message);
                }

                RunViewRule(connection, result, site,
                    "Tồn linh kiện lệch với sổ giao dịch",
                    "MES.vw_FVN_ComponentStockReconciliation", "196",
                    @"SELECT TOP 200 PartNo, N'PART/WIP', OnHandQty, ExpectedOnHandQty
FROM MES.vw_FVN_ComponentStockReconciliation
WHERE SiteCode = @site AND DiffQty <> 0
ORDER BY ABS(DiffQty) DESC, PartNo");

                RunViewRule(connection, result, site,
                    "Số lượng trên thùng lệch tồn",
                    "MES.vw_FVN_HandlingUnitInventoryReconciliation", "300",
                    @"SELECT TOP 200 PartNo, CONVERT(nvarchar(100), MaterialLotId), HandlingUnitQty, CanonicalOnHandQty
FROM MES.vw_FVN_HandlingUnitInventoryReconciliation
WHERE SiteCode = @site AND ActiveHandlingUnitCount > 0
  AND UnclassifiedHandlingUnitCount = 0 AND VarianceQty <> 0
ORDER BY ABS(VarianceQty) DESC, PartNo");

                RunInboundRiskRules(connection, result, site);

                try
                {
                    var history = new List<AiMovement>();
                    using (var command = new SqlCommand(@"SET LOCK_TIMEOUT 5000;
SELECT TOP (200001) t.InventoryTransactionId, t.PartNo,
       CONCAT(t.MovementType, '/', t.ReferenceType), t.Quantity, t.TransactionAtUtc
FROM MES.FVN_InventoryTransaction t
WHERE t.SiteCode = @site AND t.TransactionAtUtc >= DATEADD(DAY, -180, SYSUTCDATETIME())
  AND t.ReversalOfTransactionId IS NULL
  AND NOT EXISTS (SELECT 1 FROM MES.FVN_InventoryTransaction r
                  WHERE r.ReversalOfTransactionId = t.InventoryTransactionId)
ORDER BY t.TransactionAtUtc DESC", connection))
                    {
                        command.CommandTimeout = 45;
                        command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                        using (var reader = command.ExecuteReader())
                        {
                            while (reader.Read())
                            {
                                history.Add(new AiMovement
                                {
                                    Id = Convert.ToInt64(reader[0]),
                                    PartNo = Convert.ToString(reader[1]),
                                    Type = Convert.ToString(reader[2]),
                                    Quantity = Convert.ToDecimal(reader[3]),
                                    AtUtc = DateTime.SpecifyKind(reader.GetDateTime(4), DateTimeKind.Utc)
                                });
                            }
                        }
                    }
                    if (history.Count > 200000)
                    {
                        history.RemoveAt(history.Count - 1);
                        result.Skipped.Add("Lịch sử bị cắt ở 200.000 giao dịch mới nhất (từ " +
                            history[history.Count - 1].AtUtc.ToLocalTime().ToString("dd/MM/yyyy") +
                            "), mức bình thường tính trên khoảng ngắn hơn 180 ngày");
                    }
                    result.Findings.AddRange(PctpAiAnomaly.Outliers(
                        site, history, DateTime.UtcNow.AddDays(-7), learning.AcceptedQuantities()));
                    result.Findings.AddRange(PctpAiAnomaly.Stopped(site, history, DateTime.UtcNow));
                }
                catch (SqlException ex)
                {
                    result.Skipped.Add("Số lượng giao dịch bất thường: " + ex.Message);
                }
            }

            var dismissed = learning.DismissedKeys();
            result.Findings.RemoveAll(f => dismissed.Contains(f.Key));
            return result;
        }

        private static void RunInboundRiskRules(SqlConnection connection, Result result, string site)
        {
            try
            {
                object exists;
                using (var check = new SqlCommand("SELECT OBJECT_ID(N'MES.usp_FVN_AI_InboundRisk_Generate',N'P')", connection))
                    exists = check.ExecuteScalar();
                if (exists == null || exists == DBNull.Value)
                {
                    result.Skipped.Add("Rủi ro giao dịch nhập: cần migration 345.");
                    return;
                }

                foreach (string procedure in new[] { "MES.usp_FVN_AI_InboundRisk_Generate", "MES.usp_FVN_AI_Risk_Score" })
                {
                    using (var command = new SqlCommand(procedure, connection))
                    {
                        command.CommandType = CommandType.StoredProcedure;
                        command.CommandTimeout = 45;
                        command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                        command.ExecuteNonQuery();
                    }
                }

                using (var command = new SqlCommand(@"
SELECT TOP(100) InventoryTransactionId,PartNo,MovementType,Quantity,TransactionAtUtc,
       SampleCount,AvgQty,QuantityZScore,AnomalyBand
FROM MES.vw_FVN_AiInboundAnomalyFeatures
WHERE SiteCode=@site AND TransactionAtUtc>=DATEADD(DAY,-7,SYSUTCDATETIME())
  AND AnomalyBand IN('VERY_HIGH','HIGH','WATCH')
ORDER BY QuantityZScore DESC,TransactionAtUtc DESC;", connection))
                {
                    command.CommandTimeout = 30;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    using (var reader = command.ExecuteReader())
                    {
                        while (reader.Read())
                        {
                            long id = Convert.ToInt64(reader[0]);
                            string part = Convert.ToString(reader[1]);
                            decimal qty = Convert.ToDecimal(reader[3]);
                            result.Findings.Add(new AiFinding
                            {
                                Key = "INBOUND_QTY|" + site + "|" + id,
                                Rule = "Giao dịch nhập có số lượng bất thường",
                                PartNo = part,
                                Quantity = qty,
                                Detail = Convert.ToString(reader[2]) + " " + qty.ToString("#,##0.###") +
                                    ", baseline " + Convert.ToString(reader[6]) +
                                    ", z-score " + Convert.ToString(reader[7]) +
                                    ", giao dịch " + id
                            });
                        }
                    }
                }

                using (var command = new SqlCommand(@"
SELECT TOP(100) InventoryTransactionId,PartNo,MovementType,Quantity,ReceivedAtUtc,ReversalAtUtc
FROM MES.vw_FVN_AiInboundReversalOutcome
WHERE SiteCode=@site AND ReversalAtUtc>=DATEADD(DAY,-7,SYSUTCDATETIME())
ORDER BY ReversalAtUtc DESC;", connection))
                {
                    command.CommandTimeout = 30;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    using (var reader = command.ExecuteReader())
                    {
                        while (reader.Read())
                        {
                            long id = Convert.ToInt64(reader[0]);
                            string part = Convert.ToString(reader[1]);
                            decimal qty = Convert.ToDecimal(reader[3]);
                            DateTime received = reader.GetDateTime(4);
                            DateTime reversed = reader.GetDateTime(5);
                            result.Findings.Add(new AiFinding
                            {
                                Key = "INBOUND_REVERSAL|" + site + "|" + id,
                                Rule = "Giao dịch nhập đã bị đảo",
                                PartNo = part,
                                Quantity = qty,
                                Detail = Convert.ToString(reader[2]) + " " + qty.ToString("#,##0.###") +
                                    ", nhập " + received.ToLocalTime().ToString("dd/MM HH:mm") +
                                    ", đảo " + reversed.ToLocalTime().ToString("dd/MM HH:mm") +
                                    ", giao dịch gốc " + id
                            });
                        }
                    }
                }
            }
            catch (SqlException ex)
            {
                result.Skipped.Add("Rủi ro giao dịch nhập: " + ex.Message);
            }
        }

        private static void RunViewRule(SqlConnection connection, Result result, string site,
            string rule, string objectName, string migration, string sql)
        {
            try
            {
                using (var exists = new SqlCommand("SELECT OBJECT_ID(@name)", connection))
                {
                    exists.Parameters.Add("@name", SqlDbType.NVarChar, 256).Value = objectName;
                    object value = exists.ExecuteScalar();
                    if (value == null || value == DBNull.Value)
                    {
                        result.Skipped.Add(rule + ": chưa có " + objectName +
                            " (cần migration " + migration + " hoặc quyền đọc metadata).");
                        return;
                    }
                }

                using (var command = new SqlCommand("SET LOCK_TIMEOUT 5000; " + sql, connection))
                {
                    command.CommandTimeout = 30;
                    command.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                    using (var reader = command.ExecuteReader())
                    {
                        while (reader.Read())
                        {
                            string part = Convert.ToString(reader[0]);
                            string location = Convert.ToString(reader[1]);
                            decimal actual = Convert.ToDecimal(reader[2]);
                            decimal expected = Convert.ToDecimal(reader[3]);
                            result.Findings.Add(new AiFinding
                            {
                                Key = rule + "|" + site + "|" + part + "|" + location + "|" +
                                      actual.ToString(CultureInfo.InvariantCulture) + "|" +
                                      expected.ToString(CultureInfo.InvariantCulture),
                                Rule = rule,
                                PartNo = part,
                                Detail = location + ": " + actual.ToString("#,##0.##") +
                                         " / " + expected.ToString("#,##0.##")
                            });
                        }
                    }
                }
            }
            catch (SqlException ex)
            {
                result.Skipped.Add(rule + ": " + ex.Message);
            }
        }
    }
}