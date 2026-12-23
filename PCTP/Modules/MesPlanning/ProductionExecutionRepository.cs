using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionExecutionRepository : IProductionExecutionRepository
    {
        private readonly string _connectionString;

        public ProductionExecutionRepository(string connectionString = null)
        {
            _connectionString = connectionString ??
                ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public string GetPlanLineSiteCode(long planLineId)
        {
            return ScalarSite("SELECT SiteCode FROM MES.FVN_ProductionPlanLine WHERE ProductionPlanLineId=@Id", planLineId);
        }

        public string GetPlanLineDepartmentCode(long planLineId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT TOP(1) m.DepartmentCode
FROM MES.FVN_ProductionPlanLine l
JOIN MES.FVN_ProductionLotCodeMap m
 ON m.SiteCode=l.SiteCode AND m.PlanProductionLineCode=l.ProductionLineCode AND m.IsActive=1
WHERE l.ProductionPlanLineId=@Id;", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planLineId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        public decimal? GetPlanLineOutstandingComponentQty(long planLineId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT CASE WHEN NOT EXISTS
    (SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId=@Id AND Status<>'CANCELLED')
 THEN CAST(NULL AS decimal(19,6))
 ELSE ISNULL((
    SELECT SUM(CASE WHEN NetRequiredQty>IssuedQty THEN NetRequiredQty-IssuedQty ELSE 0 END)
    FROM MES.FVN_ComponentDemandLine l
    JOIN MES.FVN_ComponentDemandHeader h ON h.ComponentDemandId=l.ComponentDemandId
    WHERE h.ProductionPlanLineId=@Id AND h.Status<>'CANCELLED'
 ),0) END;", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planLineId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? (decimal?)null : Convert.ToDecimal(value);
            }
        }

        public string GetPlanLineStatus(long planLineId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT p.Status
FROM MES.FVN_ProductionPlanLine l
JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
WHERE l.ProductionPlanLineId=@Id;", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planLineId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        public string GetOrderSiteCode(long orderId)
        {
            return ScalarSite("SELECT SiteCode FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@Id", orderId);
        }

        public string GetOrderDepartmentCode(long orderId)
        {
            return ScalarSite("SELECT DepartmentCode FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@Id", orderId);
        }

        public long GetOrderPlanLineId(long orderId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT ProductionPlanLineId FROM MES.FVN_ProductionOrder WHERE ProductionOrderId=@Id;", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = orderId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? 0L : Convert.ToInt64(value);
            }
        }

        public string GetLotSiteCode(long productionLotId)
        {
            return ScalarSite("SELECT SiteCode FROM MES.FVN_ProductionLot WHERE ProductionLotId=@Id", productionLotId);
        }

        public string GetLotDepartmentCode(long productionLotId)
        {
            return ScalarSite(@"SELECT o.DepartmentCode FROM MES.FVN_ProductionLot l
                JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
                WHERE l.ProductionLotId=@Id", productionLotId);
        }

        public string GetLabelSiteCode(string labelCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT TOP(1) pl.SiteCode
                FROM MES.FVN_ProductionLabel l
                JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=l.ProductionLotId
                WHERE l.LabelCode=@LabelCode", cn))
            {
                cmd.Parameters.Add("@LabelCode", SqlDbType.VarChar, 16).Value = labelCode;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        public string GetLabelDepartmentCode(string labelCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT TOP(1) o.DepartmentCode
                FROM MES.FVN_ProductionLabel l
                JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=l.ProductionLotId
                JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId
                WHERE l.LabelCode=@LabelCode", cn))
            {
                cmd.Parameters.Add("@LabelCode", SqlDbType.VarChar, 16).Value = labelCode;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        private string ScalarSite(string sql, long id)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = id;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        public DataTable GetRoutingSteps(long productionLotId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT rs.RoutingStepId,rs.OperationNo,rs.OperationName,rs.SequenceNo,rs.TransferMode,
       rs.IsFinalOutput,pl.IsFinishedProduct,ISNULL(w.StatusCode,0) AS WorkflowStatusCode,
       CASE ISNULL(w.StatusCode,0) WHEN 0 THEN N'Chưa chuẩn bị'
            WHEN 10 THEN N'Đang chuẩn bị' WHEN 20 THEN N'Sẵn sàng'
            WHEN 30 THEN N'Đang chạy' WHEN 40 THEN N'Tạm dừng'
            WHEN 50 THEN N'Hoàn thành' WHEN 900 THEN N'Đã hủy' ELSE N'Không rõ' END AS WorkflowStatus
FROM MES.FVN_ProductionLot pl
JOIN MES.FVN_ProductionOrder po ON po.ProductionOrderId=pl.ProductionOrderId
JOIN MES.FVN_ProductionRoutingStep rs ON rs.RoutingId=po.RoutingId AND rs.IsActive=1
LEFT JOIN MES.FVN_ProductionOperationWorkflow w
 ON w.ProductionLotId=pl.ProductionLotId AND w.RoutingStepId=rs.RoutingStepId
WHERE pl.ProductionLotId=@ProductionLotId
ORDER BY rs.SequenceNo;", cn))
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public DataTable GetOrderMaterials(long orderId)
        {
            return Execute("MES.usp_FVN_ProductionOrder_MaterialList", cmd =>
                cmd.Parameters.Add("@ProductionOrderId", SqlDbType.BigInt).Value = orderId);
        }

        public DataTable CreateOrder(long planLineId, string orderNo, string actor)
        {
            return Execute("MES.usp_FVN_ProductionOrder_CreateFromPlan", cmd =>
            {
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = planLineId;
                cmd.Parameters.Add("@OrderNo", SqlDbType.NVarChar, 80).Value = orderNo;
                cmd.Parameters.Add("@CreatedBy", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public DataTable CreateLot(long orderId, DateTime producedAtUtc, decimal goodQty,
            decimal ngQty, bool finished, string lotPurposeCode, string actor)
        {
            return Execute("MES.usp_FVN_ProductionLot_Create", cmd =>
            {
                cmd.Parameters.Add("@ProductionOrderId", SqlDbType.BigInt).Value = orderId;
                cmd.Parameters.Add("@ProducedAtUtc", SqlDbType.DateTime2).Value = producedAtUtc;
                AddDecimal(cmd, "@GoodQty", goodQty);
                AddDecimal(cmd, "@NgQty", ngQty);
                cmd.Parameters.Add("@IsFinishedProduct", SqlDbType.Bit).Value = finished;
                cmd.Parameters.Add("@LotPurposeCode", SqlDbType.VarChar, 3).Value = lotPurposeCode;
                cmd.Parameters.Add("@CreatedBy", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public DataTable CompleteOperation(long productionLotId, string operationNo, decimal inputQty,
            decimal goodQty, decimal ngQty, int? inputSlotId, int? outputSlotId,
            string actor, string idempotencyKey)
        {
            return Execute("MES.usp_FVN_ProductionOperation_Complete", cmd =>
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = operationNo;
                AddDecimal(cmd, "@InputQty", inputQty);
                AddDecimal(cmd, "@GoodQty", goodQty);
                AddDecimal(cmd, "@NgQty", ngQty);
                cmd.Parameters.Add("@InputSlotId", SqlDbType.Int).Value = (object)inputSlotId ?? DBNull.Value;
                cmd.Parameters.Add("@OutputSlotId", SqlDbType.Int).Value = (object)outputSlotId ?? DBNull.Value;
                cmd.Parameters.Add("@OperatorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Remarks", SqlDbType.NVarChar, 500).Value = DBNull.Value;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
            });
        }

        public long GetExecutionLotId(long operationExecutionId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT ProductionLotId FROM MES.FVN_ProductionOperationExecution WHERE OperationExecutionId=@Id;", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = operationExecutionId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy lần hoàn thành công đoạn.");
                return Convert.ToInt64(value);
            }
        }

        public DataTable GetLatestFinalOutputExecution(long productionLotId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT TOP (1) e.OperationExecutionId,e.ProductionLotId,e.GoodQty,
       d.DistributionId,d.AllocatedQty,d.WipRemainderQty,d.Status AS DistributionStatus
FROM MES.FVN_ProductionOperationExecution e
JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId
LEFT JOIN MES.FVN_ProductionOutputDistribution d ON d.OperationExecutionId=e.OperationExecutionId
WHERE e.ProductionLotId=@ProductionLotId
  AND s.IsFinalOutput=1 AND l.IsFinishedProduct=1
ORDER BY e.OperationExecutionId DESC;", cn))
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                using (var adapter = new SqlDataAdapter(cmd))
                {
                    var table = new DataTable();
                    adapter.Fill(table);
                    return table;
                }
            }
        }

        public DataTable ListFinalOutputExecutions(long productionLotId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT e.OperationExecutionId,e.ProductionLotId,e.GoodQty,
       d.DistributionId,d.AllocatedQty,d.WipRemainderQty,d.Status AS DistributionStatus,
       d.HandedOverAtUtc,d.HandedOverBy
FROM MES.FVN_ProductionOperationExecution e
JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId
LEFT JOIN MES.FVN_ProductionOutputDistribution d ON d.OperationExecutionId=e.OperationExecutionId
WHERE e.ProductionLotId=@ProductionLotId
  AND s.IsFinalOutput=1 AND l.IsFinishedProduct=1 AND e.GoodQty>0
ORDER BY e.OperationExecutionId DESC;", cn))
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                using (var adapter = new SqlDataAdapter(cmd))
                {
                    var table = new DataTable();
                    adapter.Fill(table);
                    return table;
                }
            }
        }

        public DataTable GetOutputCustomerCandidates(long productionLotId)
        {
            return Execute("MES.usp_FVN_ProductionOutput_CustomerCandidates", cmd =>
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId);
        }

        public DataTable GetOutputDestinationCandidates(long productionLotId, string customerNo, string catalogNo)
        {
            return Execute("MES.usp_FVN_ProductionOutput_DestinationCandidates", cmd =>
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value =
                    (object)customerNo ?? DBNull.Value;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value =
                    (object)catalogNo ?? DBNull.Value;
            });
        }

        public DataTable SaveOutputDistribution(long operationExecutionId, string linesJson, string actor, string idempotencyKey)
        {
            return Execute("MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels", cmd =>
            {
                cmd.Parameters.Add("@OperationExecutionId", SqlDbType.BigInt).Value = operationExecutionId;
                cmd.Parameters.Add("@LinesJson", SqlDbType.NVarChar, -1).Value = linesJson;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
            });
        }

        public long ResolveMaterialLotIdByQr(long productionLotId, string lotNo)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT TOP(1) ml.MaterialLotId
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_ProductionLot pl ON pl.SiteCode=ml.SiteCode
WHERE pl.ProductionLotId=@ProductionLotId AND ml.LotNo=@LotNo
  AND ml.LotStatus IN('AVAILABLE','RECEIVED');", cn))
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo;
                cn.Open();
                var value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy LOT linh kiện trong cùng Site với LOT sản xuất.");
                return Convert.ToInt64(value);
            }
        }

        public DataTable ConsumeMaterialByQr(long orderMaterialId, long productionLotId, string qrRawValue,
            int fromSlotId, decimal quantity, string actor, string idempotencyKey)
        {
            return Execute("MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit", cmd =>
            {
                cmd.Parameters.Add("@ProductionOrderMaterialId", SqlDbType.BigInt).Value = orderMaterialId;
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(qrRawValue, "MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit");
                cmd.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                AddDecimal(cmd, "@Quantity", quantity);
                cmd.Parameters.Add("@OperatorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
            });
        }

        public DataTable ConsumeMaterial(long orderMaterialId, long productionLotId, long materialLotId,
            int fromSlotId, decimal quantity, string actor, string idempotencyKey)
        {
            return Execute("MES.usp_FVN_ProductionMaterial_Consume", cmd =>
            {
                cmd.Parameters.Add("@ProductionOrderMaterialId", SqlDbType.BigInt).Value = orderMaterialId;
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                cmd.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                AddDecimal(cmd, "@Quantity", quantity);
                cmd.Parameters.Add("@OperatorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
                cmd.Parameters.Add("@QrRawValue", SqlDbType.NVarChar, 1000).Value = DBNull.Value;
            });
        }

        public DataTable PrepareLabels(long productionLotId, string operationNo, int targetQty, string actor)
        {
            return Execute("MES.usp_FVN_ProductionLabel_Prepare", cmd =>
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = operationNo;
                cmd.Parameters.Add("@TargetQty", SqlDbType.Int).Value = targetQty;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public DataTable PrintLabels(long productionLotId, string operationNo, string actor, bool isReprint)
        {
            return Execute("MES.usp_FVN_ProductionLabel_Print", cmd =>
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = operationNo;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@IsReprint", SqlDbType.Bit).Value = isReprint;
            });
        }

        public DataTable ApplyLabel(string labelCode, string operationNo, string actor)
        {
            return Execute("MES.usp_FVN_ProductionLabel_Apply", cmd =>
            {
                cmd.Parameters.Add("@LabelCode", SqlDbType.VarChar, 16).Value = labelCode;
                cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = operationNo;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public DataTable VoidLabel(string labelCode, string actor, string reason)
        {
            return Execute("MES.usp_FVN_ProductionLabel_Void", cmd =>
            {
                cmd.Parameters.Add("@LabelCode", SqlDbType.VarChar, 16).Value = labelCode;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value = reason;
            });
        }

        private DataTable Execute(string procedure, Action<SqlCommand> bind)
        {
            using (var connection = new SqlConnection(_connectionString))
            using (var command = new SqlCommand(procedure, connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 90;
                bind(command);
                var result = new DataTable();
                using (var adapter = new SqlDataAdapter(command))
                    adapter.Fill(result);
                return result;
            }
        }

        private static void AddDecimal(SqlCommand command, string name, decimal value)
        {
            var parameter = command.Parameters.Add(name, SqlDbType.Decimal);
            parameter.Precision = 19;
            parameter.Scale = 6;
            parameter.Value = value;
        }
    }
}
