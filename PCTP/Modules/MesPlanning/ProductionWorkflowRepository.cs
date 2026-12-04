using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionWorkflowRepository : IProductionWorkflowRepository
    {
        private readonly string _connectionString;
        public ProductionWorkflowRepository(string connectionString = null)
        {
            _connectionString = connectionString ??
                ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public int GetCurrentStatus(string entityType, long entityId, long? relatedId)
        {
            string sql;
            if (string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT WorkflowStatusCode FROM MES.FVN_ProductionPlan WHERE ProductionPlanId=@EntityId";
            else if (string.Equals(entityType, "ORDER", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT WorkflowStatusCode FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@EntityId";
            else if (string.Equals(entityType, "OPERATION", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT StatusCode FROM MES.FVN_ProductionOperationWorkflow WHERE ProductionLotId=@EntityId AND RoutingStepId=@RelatedId";
            else throw new ArgumentException("EntityType chỉ nhận PLAN, ORDER hoặc OPERATION.");

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                cmd.Parameters.Add("@RelatedId", SqlDbType.BigInt).Value = (object)relatedId ?? DBNull.Value;
                cn.Open();
                var value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy trạng thái workflow của đối tượng.");
                return Convert.ToInt32(value);
            }
        }

        public DataTable GetEntitySites(string entityType, long entityId)
        {
            string sql;
            if (string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT DISTINCT SiteCode FROM MES.FVN_ProductionPlanLine WHERE ProductionPlanId=@EntityId";
            else if (string.Equals(entityType, "ORDER", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT SiteCode FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@EntityId";
            else if (string.Equals(entityType, "OPERATION", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT SiteCode FROM MES.FVN_ProductionLot WHERE ProductionLotId=@EntityId";
            else if (string.Equals(entityType, "DELIVERY", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT SiteCode FROM dbo.FVN_LUUPHIEUGIAOHANG WHERE DeliveryRowId=@EntityId";
            else throw new ArgumentException("EntityType chỉ nhận PLAN, ORDER, OPERATION hoặc DELIVERY.");

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                var result = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
                return result;
            }
        }

        public DataTable GetEntityDepartments(string entityType, long entityId)
        {
            string sql;
            if (string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase))
                sql = @"SELECT DISTINCT m.DepartmentCode
FROM MES.FVN_ProductionPlanLine l
JOIN MES.FVN_ProductionLotCodeMap m
 ON m.SiteCode=l.SiteCode AND m.PlanProductionLineCode=l.ProductionLineCode
WHERE l.ProductionPlanId=@EntityId";
            else if (string.Equals(entityType, "ORDER", StringComparison.OrdinalIgnoreCase))
                sql = "SELECT DepartmentCode FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@EntityId";
            else if (string.Equals(entityType, "OPERATION", StringComparison.OrdinalIgnoreCase))
                sql = @"SELECT o.DepartmentCode FROM MES.FVN_ProductionLot l
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
WHERE l.ProductionLotId=@EntityId";
            else throw new ArgumentException("EntityType chỉ nhận PLAN, ORDER hoặc OPERATION.");

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                var result = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
                return result;
            }
        }

        public DataTable Transition(string entityType, long entityId, long? relatedId, int fromStatus,
            int toStatus, string actor, string reason, string correlationId)
        {
            bool firmPlan = string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase) && toStatus == 20;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(firmPlan
                ? "MES.usp_FVN_ProductionPlan_Firm"
                : "MES.usp_FVN_ProductionWorkflow_Transition", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 120;
                if (firmPlan)
                {
                    cmd.Parameters.Add("@ProductionPlanId", SqlDbType.BigInt).Value = entityId;
                    cmd.Parameters.Add("@FromStatus", SqlDbType.Int).Value = fromStatus;
                    cmd.Parameters.Add("@ToStatus", SqlDbType.Int).Value = toStatus;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                    cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = (object)reason ?? DBNull.Value;
                    Guid firmCorrelation;
                    cmd.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value =
                        Guid.TryParse(correlationId, out firmCorrelation) ? (object)firmCorrelation : DBNull.Value;
                }
                else
                {
                    cmd.Parameters.Add("@EntityType", SqlDbType.VarChar, 20).Value = entityType;
                    cmd.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                    cmd.Parameters.Add("@RelatedId", SqlDbType.BigInt).Value = (object)relatedId ?? DBNull.Value;
                    cmd.Parameters.Add("@FromStatus", SqlDbType.Int).Value = fromStatus;
                    cmd.Parameters.Add("@ToStatus", SqlDbType.Int).Value = toStatus;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                    cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = (object)reason ?? DBNull.Value;
                    Guid correlation;
                    cmd.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value =
                        Guid.TryParse(correlationId, out correlation) ? (object)correlation : DBNull.Value;
                }
                var result = new DataTable();
                try
                {
                    // Fill a DataSet, not a DataTable: the workflow / demand procedures return one result set per plan line and may THROW
                    // after the first one. Fill(DataTable) reads only the first result set and ADO.NET drops a later error on Close, so a
                    // rolled-back FIRM looked like a success. Fill(DataSet) consumes every result set and surfaces the SQL error.
                    var all = new DataSet();
                    using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(all);
                    if (all.Tables.Count > 0) result = all.Tables[0];
                }
                catch (SqlException ex) when (firmPlan && ex.Number == 2812)
                {
                    // 2812 = stored procedure not found: the database misses the FIRM procedure chain (migrations 038 / 181).
                    throw new InvalidOperationException(
                        "Database chưa có thủ tục MES.usp_FVN_ProductionPlan_Firm (chốt kế hoạch). " +
                        "Chạy migration SQL/FVN_PCTP/05_MES/Migrations/181_MES_RepairFirmPlanProcedures.sql trong database FVN_PCTP rồi chốt lại.", ex);
                }
                if (string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase))
                    EnsurePlanReachedStatus(entityId, toStatus);
                return result;
            }
        }

        /// <summary>
        /// Belt and braces: after a PLAN transition the plan must really be in the target state. If SQL returned without an error but the
        /// state did not change (the transaction was rolled back), say so instead of reporting success.
        /// </summary>
        private void EnsurePlanReachedStatus(long planId, int expectedStatus)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT ISNULL(WorkflowStatusCode, 0) FROM MES.FVN_ProductionPlan WHERE ProductionPlanId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planId;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value || Convert.ToInt32(value) != expectedStatus)
                    throw new InvalidOperationException(
                        "SQL không báo lỗi nhưng kế hoạch chưa chuyển sang trạng thái " + expectedStatus +
                        " (giao dịch đã bị hủy). Kiểm tra BOM IFS hiệu lực của các mã hàng trong kế hoạch rồi thử lại.");
            }
        }

        public DataTable GetTimeline(string entityType, long entityId)
        {
            bool delivery = string.Equals(entityType, "DELIVERY", StringComparison.OrdinalIgnoreCase);
            string deliverySite = null;
            if (delivery)
            {
                using (var siteConnection = new SqlConnection(_connectionString))
                using (var siteCommand = new SqlCommand(
                    "SELECT SiteCode FROM dbo.FVN_LUUPHIEUGIAOHANG WHERE DeliveryRowId=@EntityId", siteConnection))
                {
                    siteCommand.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                    siteConnection.Open();
                    object siteValue = siteCommand.ExecuteScalar();
                    deliverySite = siteValue == null || siteValue == DBNull.Value ? null : Convert.ToString(siteValue);
                    if (string.IsNullOrWhiteSpace(deliverySite))
                        throw new InvalidOperationException("Không tìm thấy SiteCode của phiếu giao.");
                }
            }
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(delivery ? "MES.usp_FVN_DeliveryGenealogy_Timeline" : "MES.usp_FVN_ProductionWorkflow_Timeline", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                if (delivery)
                {
                    cmd.Parameters.Add("@DeliveryRowId", SqlDbType.BigInt).Value = entityId;
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = deliverySite;
                }
                else
                {
                    cmd.Parameters.Add("@EntityType", SqlDbType.VarChar, 20).Value = entityType;
                    cmd.Parameters.Add("@EntityId", SqlDbType.BigInt).Value = entityId;
                }
                var result = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
                return result;
            }
        }
    }
}