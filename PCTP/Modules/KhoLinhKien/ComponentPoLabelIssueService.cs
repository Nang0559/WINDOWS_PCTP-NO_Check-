using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Tem linh kiện trước nhận hàng theo chuẩn tem duy nhất (docs/LABEL_PRE_RECEIPT_REMOVAL.md §2, §5):
    /// <c>PlanLabels</c> (SQL cấp LabelId theo PlanKey) → FvnLabelIssuer.Issue (C# dựng QR v3, một LOT) →
    /// <c>IssueLabels</c> (SQL đối chiếu từng QR với kế hoạch rồi tạo HU AWAITING_RECEIPT + FVN_ComponentLot trong một giao dịch).
    /// Không dựng <c>FVN1|lot|stt</c>, không dùng ComponentLabel_Reserve/ComponentPO_LabelData/ComponentLotLabelHistory.
    /// </summary>
    public static class ComponentPoLabelIssueService
    {
        /// <summary>Kế hoạch tem còn thiếu của PO (rỗng khi đã phát hành đủ). Gọi lại cùng PO/ngày ⇒ cùng LabelId.</summary>
        public static IList<ComponentPoLabelPlanRow> Plan(long purchaseOrderId, DateTime? lotIssueDate)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_PlanLabels", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@LotIssueDate", SqlDbType.Date).Value =
                    lotIssueDate.HasValue ? (object)lotIssueDate.Value.Date : DBNull.Value;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
            }
            return ComponentPoLabelIssuePlan.ReadPlan(table);
        }

        /// <summary>Phát hành toàn bộ phần tem còn thiếu của PO. Trả các HU AWAITING_RECEIPT vừa tạo (rỗng nếu không còn tem nào cần phát hành).</summary>
        public static DataTable IssueAll(long purchaseOrderId, DateTime? lotIssueDate, out IList<FvnIssuedLabel> labels)
        {
            labels = new List<FvnIssuedLabel>();
            IList<ComponentPoLabelPlanRow> plan = Plan(purchaseOrderId, lotIssueDate);
            if (plan.Count == 0) return new DataTable();
            string actor = Actor();
            labels = ComponentPoLabelIssuePlan.BuildLabels(plan, new SqlLabelIdAllocator(), actor);
            return Issue(purchaseOrderId, plan[0].LotIssueDate, actor, ComponentPoLabelIssuePlan.ToLabelQrTable(labels));
        }

        private static DataTable Issue(long purchaseOrderId, DateTime lotIssueDate, string actor, DataTable labelQr)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_IssueLabels", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = actor;
                cmd.Parameters.Add("@LotIssueDate", SqlDbType.Date).Value = lotIssueDate.Date;
                SqlParameter p = cmd.Parameters.Add("@Labels", SqlDbType.Structured);
                p.TypeName = "MES.tt_FVN_LabelQr";
                p.Value = labelQr;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        internal static IList<ComponentPoLabelPlanRow> ReadPlan(DataTable table)
        {
            var rows = new List<ComponentPoLabelPlanRow>(table.Rows.Count);
            foreach (DataRow r in table.Rows)
                rows.Add(new ComponentPoLabelPlanRow
                {
                    PurchaseOrderLineId = Convert.ToInt64(r["PurchaseOrderLineId"]),
                    LineNo = Convert.ToInt32(r["LineNo"]),
                    Seq = Convert.ToInt32(r["Seq"]),
                    TemNo = Convert.ToInt32(r["TemNo"]),
                    PlanKey = Convert.ToString(r["PlanKey"]),
                    LabelId = Convert.ToString(r["LabelId"]),
                    SiteCode = Convert.ToString(r["SiteCode"]),
                    PartNo = Convert.ToString(r["PartNo"]),
                    LotNo = Convert.ToString(r["LotNo"]),
                    Qty = Convert.ToDecimal(r["Qty"]),
                    Uom = Convert.ToString(r["Uom"]),
                    LotIssueDate = Convert.ToDateTime(r["LotIssueDate"])
                });
            return rows;
        }

        private static string Actor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
            }
            catch { return Environment.UserName; }
        }
    }
}
