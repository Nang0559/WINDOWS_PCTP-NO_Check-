using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Truy vấn và lệnh bổ sung cho phân chia sản lượng (migration 254).</summary>
    public static class ProductionOutputRepository
    {
        /// <summary>Slot khu WIP nhận được tồn (đã gắn Location) trong Site của LOT; A0 đứng đầu.</summary>
        public static DataTable ListWipSlots(long productionLotId)
        {
            return Query(@"
SELECT s.SlotId,
       s.WarehouseName + N' / ' + s.RackName + N' / ' + CONVERT(nvarchar(20), s.SlotNumber) + N'  (' + s.LocationNo + N')' AS [Text]
FROM MES.FVN_ProductionLot l
JOIN MES.vw_FVN_SlotMesLocationStatus s ON s.SiteCode = l.SiteCode
WHERE l.ProductionLotId = @Id AND s.AreaCode = 'WIP' AND s.MapStatus = 'READY'
ORDER BY s.IsVirtualA0 DESC, s.WarehouseName, s.RackName, s.SlotNumber;", new SqlParameter("@Id", productionLotId));
        }

        public static DataRow GetContext(long operationExecutionId)
        {
            DataTable t = Query(@"
SELECT o.SiteCode,o.OrderNo,o.ProductPartNo,o.PlannedQty,ml.LotNo,g.ProductionLotCode,e.GoodQty,
       ng.Qty AS LotNgQty,
       o.PlannedQty-ISNULL(done.GoodQty,0)-ISNULL(done.NgQty,0) AS PlanDifferenceQty,
       ISNULL((SELECT CASE WHEN d.HandedOverAtUtc IS NULL THEN 0 ELSE 1 END
        FROM MES.FVN_ProductionOutputDistribution d
        WHERE d.OperationExecutionId=e.OperationExecutionId AND d.Status='RECORDED'),0) AS HandedOverCount,
       (SELECT COUNT(*) FROM MES.FVN_ProductionOutputDistribution c
        WHERE c.OperationExecutionId=e.OperationExecutionId AND c.Status='CANCELLED') AS CancelledCount
FROM MES.FVN_ProductionOperationExecution e
JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
LEFT JOIN MES.FVN_LotCodeRegistration g ON g.MaterialLotId=l.MaterialLotId
OUTER APPLY (SELECT SUM(NgQty) AS Qty FROM MES.FVN_ProductionOperationExecution
             WHERE ProductionLotId=l.ProductionLotId) ng
OUTER APPLY (SELECT SUM(CASE WHEN s.IsFinalOutput=1 THEN x.GoodQty ELSE 0 END) AS GoodQty, SUM(x.NgQty) AS NgQty
             FROM MES.FVN_ProductionOperationExecution x
             JOIN MES.FVN_ProductionLot xl ON xl.ProductionLotId=x.ProductionLotId
             JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=x.RoutingStepId
             WHERE xl.ProductionOrderId=o.ProductionOrderId) done
WHERE e.OperationExecutionId=@Id;", P("@Id", operationExecutionId));
            if (t.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy lần hoàn thành công đoạn.");
            return t.Rows[0];
        }

        public static void ConfirmLot(long operationExecutionId, string siteCode)
        {
            Demand("CONFIRM", siteCode);
            Procedure("MES.usp_FVN_ProductionOutput_LotConfirm",
                P("@OperationExecutionId", operationExecutionId), P("@ActorCode", AuthorizationGuard.ActorCode));
        }

        /// <param name="action">PRINTED hoặc HANDOVER.</param>
        public static void SetPackageState(long operationExecutionId, string siteCode, string action)
        {
            Demand(action == "PRINTED" ? "PRINT" : "CONFIRM", siteCode);
            Procedure("MES.usp_FVN_ProductionOutput_PackageState",
                P("@OperationExecutionId", operationExecutionId), P("@Action", action),
                P("@ActorCode", AuthorizationGuard.ActorCode));
        }

        /// <summary>True while any output line still needs a pallet/carton package or its first successful print.</summary>
        public static bool HasUnprintedPackages(long operationExecutionId)
        {
            DataTable t = Query(@"
SELECT CASE WHEN EXISTS
(
    SELECT 1
    FROM MES.FVN_ProductionOutputDistribution d
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
    LEFT JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
    WHERE d.OperationExecutionId=@Id AND d.Status='RECORDED'
      AND (v.VoucherId IS NULL OR v.PackageStatus<>'PRINTED')
) THEN 1 ELSE 0 END AS HasUnprinted;", P("@Id", operationExecutionId));
            return t.Rows.Count > 0 && Convert.ToBoolean(t.Rows[0]["HasUnprinted"]);
        }

        public static void CancelDistribution(long operationExecutionId, string siteCode, string reason)
        {
            Demand("CANCEL", siteCode);
            Procedure("MES.usp_FVN_ProductionOutputDistribution_Cancel", P("@OperationExecutionId", operationExecutionId),
                P("@Reason", reason), P("@ActorCode", AuthorizationGuard.ActorCode));
        }

        public static DataTable GetDestinationRules(string siteCode)
        {
            Demand("VIEW", siteCode);
            return Query(@"
SELECT r.RuleId,r.PartNo,r.CustomerNo,r.CatalogNo,r.DestinationSlotId,sm.LocationNo,
       r.QtyPerCarton,r.QtyPerPallet,r.EffectiveFrom,r.EffectiveTo,r.IsActive
FROM MES.FVN_ProductionOutputDestinationRule r
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=r.SiteCode AND sm.SlotId=r.DestinationSlotId AND sm.IsPrimary=1
WHERE r.SiteCode=@Site ORDER BY r.PartNo,r.CustomerNo,r.RuleId;", P("@Site", siteCode));
        }

        public static DataTable GetFgSlots(string siteCode)
        {
            return Query(@"
SELECT sm.SlotId,sm.LocationNo FROM dbo.FVN_SlotMesLocation sm
JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
WHERE sm.SiteCode=@Site AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG'
ORDER BY sm.LocationNo,sm.SlotId;", P("@Site", siteCode));
        }

        public static void SaveDestinationRule(long? ruleId, string siteCode, string partNo, string customerNo,
            string catalogNo, int slotId, int? qtyPerCarton, int? qtyPerPallet, DateTime from, DateTime? to, bool active)
        {
            Demand("CREATE", siteCode);
            Procedure("MES.usp_FVN_ProductionOutputDestinationRule_Save",
                P("@RuleId", ruleId), P("@SiteCode", siteCode), P("@PartNo", partNo), P("@CustomerNo", customerNo),
                P("@CatalogNo", catalogNo), P("@DestinationSlotId", slotId), P("@QtyPerCarton", qtyPerCarton),
                P("@QtyPerPallet", qtyPerPallet), P("@EffectiveFrom", from.Date), P("@EffectiveTo", to),
                P("@IsActive", active), P("@ActorCode", AuthorizationGuard.ActorCode));
        }

        /// <summary>Dòng phân chia hiện có của LOT + nơi dãy số Pallet sẽ nối tiếp (migration 335).</summary>
        public static DataTable GetSupplementContext(long productionLotId, string siteCode)
        {
            Demand("CONFIRM", siteCode);
            return QueryProcedure("MES.usp_FVN_ProductionOutputSupplement_Context", P("@ProductionLotId", productionLotId));
        }

        /// <summary>
        /// Ghi nhận bản ghi bổ sung (lần B) cho cùng LOT; tự bàn giao kho. Trả SupplementId.
        /// linesJson: [{"baseDistributionLineId":n,"qty":n}]
        /// </summary>
        public static long RecordSupplement(long productionLotId, string siteCode, string linesJson, string reason,
            string idempotencyKey)
        {
            Demand("CONFIRM", siteCode);
            DataTable t = QueryProcedure("MES.usp_FVN_ProductionOutputSupplement_Record",
                P("@ProductionLotId", productionLotId), P("@LinesJson", linesJson), P("@Reason", reason),
                P("@ActorCode", AuthorizationGuard.ActorCode), P("@IdempotencyKey", idempotencyKey));
            if (t.Rows.Count == 0) throw new InvalidOperationException("Không nhận được kết quả ghi nhận bổ sung.");
            return Convert.ToInt64(t.Rows[0]["SupplementId"]);
        }

        public static void MarkSupplementPrinted(long supplementId, string siteCode)
        {
            Demand("PRINT", siteCode);
            Procedure("MES.usp_FVN_ProductionOutputSupplement_MarkPrinted",
                P("@SupplementId", supplementId), P("@ActorCode", AuthorizationGuard.ActorCode));
        }

        private static void Demand(string action, string siteCode)
        {
            AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_EXECUTION", action, "SITE", siteCode, siteCode);
        }

        private static SqlParameter P(string name, object value)
        {
            return new SqlParameter(name, value ?? DBNull.Value);
        }

        private static SqlConnection Open()
        {
            var setting = ConfigurationManager.ConnectionStrings["FVN_PCTP"];
            if (setting == null) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var cn = new SqlConnection(setting.ConnectionString);
            cn.Open();
            return cn;
        }

        private static DataTable Query(string sql, params SqlParameter[] parameters)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.AddRange(parameters);
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        private static DataTable QueryProcedure(string name, params SqlParameter[] parameters)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(name, cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.AddRange(parameters);
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                return set.Tables.Count == 0 ? new DataTable() : set.Tables[0];
            }
        }

        private static void Procedure(string name, params SqlParameter[] parameters)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(name, cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.AddRange(parameters);
                cmd.ExecuteNonQuery();
            }
        }
    }
}
