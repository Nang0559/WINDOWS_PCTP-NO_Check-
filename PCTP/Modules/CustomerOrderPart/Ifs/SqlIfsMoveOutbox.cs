using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.CustomerOrderPart.Ifs
{
    /// <summary>Outbox trên SQL Server qua các procedure của migration 265.</summary>
    public sealed class SqlIfsMoveOutbox : IIfsMoveOutbox
    {
        private readonly string _cs;
        public SqlIfsMoveOutbox(string connectionString)
        {
            if (string.IsNullOrWhiteSpace(connectionString)) throw new ArgumentException("Thiếu connection string FVN_PCTP.");
            _cs = connectionString;
        }

        public IList<IfsMoveEvent> Claim(int batchSize, Guid leaseToken)
        {
            var list = new List<IfsMoveEvent>();
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIfsOutbox_Claim", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@BatchSize", SqlDbType.Int).Value = batchSize;
                cmd.Parameters.Add("@LeaseToken", SqlDbType.UniqueIdentifier).Value = leaseToken;
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read())
                        list.Add(new IfsMoveEvent
                        {
                            OutboxId = Convert.ToInt64(rd["OutboxId"]), EventUid = (Guid)rd["EventUid"],
                            EventKey = Convert.ToString(rd["EventKey"]),
                            InventoryTransactionId = Convert.ToInt64(rd["InventoryTransactionId"]),
                            SiteCode = Convert.ToString(rd["SiteCode"]), PartNo = Convert.ToString(rd["PartNo"]),
                            LotNo = Convert.ToString(rd["LotNo"]), Quantity = Convert.ToDecimal(rd["Quantity"]),
                            UomCode = Convert.ToString(rd["UomCode"]),
                            FromLocationNo = Convert.ToString(rd["FromLocationNo"]), ToLocationNo = Convert.ToString(rd["ToLocationNo"]),
                            AttemptCount = Convert.ToInt32(rd["AttemptCount"]), LeaseToken = (Guid)rd["LeaseToken"]
                        });
            }
            return list;
        }

        public void Acknowledge(long outboxId, Guid leaseToken, string externalTransactionId)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIfsOutbox_Acknowledge", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@OutboxId", SqlDbType.BigInt).Value = outboxId;
                cmd.Parameters.Add("@LeaseToken", SqlDbType.UniqueIdentifier).Value = leaseToken;
                cmd.Parameters.Add("@ExternalTransactionId", SqlDbType.NVarChar, 120).Value = externalTransactionId;
                cn.Open(); cmd.ExecuteNonQuery();
            }
        }

        public void Fail(long outboxId, Guid leaseToken, string error, bool retryable)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIfsOutbox_Fail", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@OutboxId", SqlDbType.BigInt).Value = outboxId;
                cmd.Parameters.Add("@LeaseToken", SqlDbType.UniqueIdentifier).Value = leaseToken;
                cmd.Parameters.Add("@ErrorMessage", SqlDbType.NVarChar, 2000).Value = error ?? string.Empty;
                cmd.Parameters.Add("@Retryable", SqlDbType.Bit).Value = retryable;
                cn.Open(); cmd.ExecuteNonQuery();
            }
        }
    }
}
