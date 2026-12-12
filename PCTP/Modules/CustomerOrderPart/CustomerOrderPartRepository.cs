using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>Truy cập SQL cho luồng CORQ (migration 260–267). Chỉ gọi stored procedure / view đã có; không DDL.</summary>
    public sealed class CustomerOrderPartRepository
    {
        private readonly string _cs;

        public CustomerOrderPartRepository(string connectionString = null)
        {
            _cs = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        private static object Db(string s) { return string.IsNullOrWhiteSpace(s) ? (object)DBNull.Value : s.Trim(); }

        private DataTable Fill(SqlCommand cmd)
        {
            var dt = new DataTable();
            using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
            return dt;
        }

        public DataTable ListFgSlots(string site)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT s.SlotId, s.SlotNumber, sm.LocationNo
FROM dbo.FVN_InventoryAreaSlot a
JOIN dbo.FVN_Slot s ON s.SiteCode=a.SiteCode AND s.SlotId=a.SlotId AND s.IsActive=1
JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=a.SiteCode AND sm.SlotId=a.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
WHERE a.SiteCode=@SiteCode AND a.AreaCode='FG' AND a.IsActive=1
ORDER BY sm.LocationNo, s.SlotNumber;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                return Fill(cmd);
            }
        }

        public DataTable ListRules(string site, string customer, string part)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartSupplyRule_List", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = Db(customer);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = Db(part);
                return Fill(cmd);
            }
        }

        public DataTable SaveRule(string site, string customer, string part, int slotId, bool active, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartSupplyRule_Save", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = part;
                cmd.Parameters.Add("@DestinationSlotId", SqlDbType.Int).Value = slotId;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = active;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                return Fill(cmd);
            }
        }

        public DataTable SaveSourcePolicy(string site, string customer, string part, bool active, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartSourcePolicy_Save", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = part;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = active;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                return Fill(cmd);
            }
        }

        public DataTable ListQueue(string site, string status, string customer, string part)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartRequest_Queue", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Status", SqlDbType.VarChar, 20).Value = Db(status);
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = Db(customer);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = Db(part);
                cmd.Parameters.Add("@DestinationSlotId", SqlDbType.Int).Value = DBNull.Value;
                DataTable q = Fill(cmd);
                q.Columns.Add("IfsOpenCount", typeof(int));
                q.Columns.Add("IfsDeadCount", typeof(int));
                q.Columns.Add("IfsAckCount", typeof(int));
                using (var cmd2 = new SqlCommand(@"
SELECT s.RequestId, s.IfsOpenCount, s.IfsDeadCount, s.IfsAckCount
FROM MES.vw_FVN_CustomerOrderPartRequestIfsStatus s
JOIN MES.FVN_CustomerOrderPartRequest r ON r.RequestId=s.RequestId
WHERE r.SiteCode=@SiteCode;", cn))
                {
                    cmd2.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                    DataTable st = Fill(cmd2);
                    foreach (DataRow s in st.Rows)
                    {
                        DataRow[] hit = q.Select("RequestId=" + Convert.ToInt64(s["RequestId"]));
                        if (hit.Length == 0) continue;
                        hit[0]["IfsOpenCount"] = s["IfsOpenCount"];
                        hit[0]["IfsDeadCount"] = s["IfsDeadCount"];
                        hit[0]["IfsAckCount"] = s["IfsAckCount"];
                    }
                }
                return q;
            }
        }

        public DataTable ListReconciliation(string site)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT RequestNo, CustomerNo, OrderNo, CustomerPartNo, StockPartNo, RequestedQty, IssuedPartQty, DeliveredQty,
       AwaitingDeliveryQty, CurrentFgQty, FgDifferenceQty, RequestStatus
FROM MES.vw_FVN_CustomerOrderPartRequestReconciliation
WHERE SiteCode=@SiteCode
ORDER BY RequestId DESC;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                return Fill(cmd);
            }
        }

        public DataTable Cancel(long requestId, string actor, string reason)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartRequest_Cancel", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@RequestId", SqlDbType.BigInt).Value = requestId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                return Fill(cmd);
            }
        }

        /// <summary>Cùng truy vấn như màn Xuất linh kiện PART → WIP (ComponentDemandRepository.GetScannedLot).</summary>
        public DataTable GetScannedLot(string site, string lotNo)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT lot.MaterialLotId,lot.LotNo,lot.PartNo,la.AreaCode,b.StockState,b.LocationNo,
       la.RepresentativeSlotId AS SlotId,b.OnHandQty,b.OnHandQty-b.ReservedQty AS AvailableQty
FROM MES.FVN_MaterialLot lot
LEFT JOIN MES.FVN_InventoryBalance b ON b.SiteCode=lot.SiteCode AND b.MaterialLotId=lot.MaterialLotId AND b.OnHandQty>0
LEFT JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo AND la.AreaCount=1
WHERE lot.SiteCode=@SiteCode AND lot.LotNo=@LotNo
ORDER BY CASE la.AreaCode WHEN 'PART' THEN 0 ELSE 1 END,b.LocationNo;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo;
                return Fill(cmd);
            }
        }

        public DataTable Issue(long requestId, long lotId, int fromSlotId, decimal qty, string key, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartRequest_Issue", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure; cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@RequestId", SqlDbType.BigInt).Value = requestId;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = lotId;
                cmd.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                var p = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); p.Precision = 19; p.Scale = 6; p.Value = qty;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = key;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                return Fill(cmd);
            }
        }

        /// <summary>Dòng xuất PART → FG chưa được kho FG nhận xong và chưa trả hết (migration 268/269).</summary>
        public DataTable ListReceiveWorklist(string site)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT IssueLineId, RequestId, RequestNo, RequestStatus, CustomerNo, OrderNo, CustomerPartNo, StockPartNo,
       MaterialLotId, LotNo, FgSlotId, FgLocationNo, PartSlotId, IssuedQty, ReturnedQty, ReceivedQty,
       OutstandingQty, ReceiveStatus, IssuedBy, IssuedAtUtc
FROM MES.vw_FVN_CustomerOrderPartReceiveWorklist
WHERE SiteCode=@SiteCode
ORDER BY IssuedAtUtc, IssueLineId;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                return Fill(cmd);
            }
        }

        public DataTable Receive(long issueLineId, decimal qty, string key, string actor, string note)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIssue_Receive", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure; cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@IssueLineId", SqlDbType.BigInt).Value = issueLineId;
                var p = cmd.Parameters.Add("@ReceivedQty", SqlDbType.Decimal); p.Precision = 19; p.Scale = 6; p.Value = qty;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = key;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 200).Value = Db(note);
                return Fill(cmd);
            }
        }

        /// <summary>Trả phần CHƯA NHẬN từ slot FG (BLOCKED) về slot PART và mở lại request (migration 269).</summary>
        public DataTable Return(long issueLineId, decimal qty, string reason, string key, string actor, string note)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIssue_Return", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure; cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@IssueLineId", SqlDbType.BigInt).Value = issueLineId;
                var p = cmd.Parameters.Add("@ReturnedQty", SqlDbType.Decimal); p.Precision = 19; p.Scale = 6; p.Value = qty;
                cmd.Parameters.Add("@ReasonCode", SqlDbType.VarChar, 20).Value = reason;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = key;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 200).Value = Db(note);
                return Fill(cmd);
            }
        }

        public DataTable ListOutbox(string site, string status)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIfsOutbox_List", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Status", SqlDbType.VarChar, 16).Value = Db(status);
                return Fill(cmd);
            }
        }

        public DataTable RequeueOutbox(long outboxId, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartIfsOutbox_Requeue", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@OutboxId", SqlDbType.BigInt).Value = outboxId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                return Fill(cmd);
            }
        }
    }
}
