using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Modules.MesPlanning;
using PCTP.Shared.Labels;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// WP5: ghép LOT ở phiếu giao qua chứng từ HU chung (MES.FVN_HandlingUnitOperation), thay đường chứng từ giữ chỗ FVN_FgLotCombine.
    /// Mỗi thùng cần lấy một phần được TÁCH THẬT (2 HU mới, thùng gốc RETIRED) rồi mọi thùng nguyên được GHÉP thành một HU nhiều LOT mới.
    /// Có thể chạy lại sau lỗi giữa chừng: kế hoạch luôn lập lại từ tồn thùng hiện tại nên thùng đã tách thành thùng nguyên.
    /// </summary>
    public static class FgDeliveryHuMergeService
    {
        [Obsolete("MES.usp_FVN_Delivery_FgCombinePicks đã bị loại bỏ (migration 380).")]
        public static DataTable LoadPicks(Guid deliverySessionId)
        {
            throw new NotSupportedException("MES.usp_FVN_Delivery_FgCombinePicks đã bị loại bỏ (migration 380). Hãy dùng MES.usp_FVN_LotPlan_* và chứng từ HU chung.");
        }

        /// <summary>Làm một dòng giao. Ném lỗi (đã hủy chứng từ đang mở) nếu không in đạt; trả mã QR HU ghép mới.</summary>
        public static string ExecuteLine(string site, Guid deliverySessionId, FgDeliveryLinePlan plan)
        {
            if (plan == null) throw new ArgumentNullException("plan");
            string problem = FgDeliveryHuPlanner.Problem(plan, IsMultiLotAllowedForFg());
            if (problem != null) throw new InvalidOperationException(problem);

            string template = TachLotPrintService.IsYmvnPart(site, plan.PartNo) ? "GHEPLOT_YMVN" : "GHEPLOT";
            string version = LabelLayoutStore.GetVersion(template);
            LotAllocationService.DemandLayoutSchema();
            List<List<CartonPiece>> boxes = CartonLayout.Build(FgDeliveryHuPlanner.Pieces(plan), plan.PackQty.Value);

            var results = CartonLayout.ExecuteByLot(boxes,
                (qr, parts) =>
                {
                    HandlingUnitOperationDraft split = HandlingUnitOperationService.DraftSplitByLot(site, qr, parts,
                        "Giao hàng: tách thùng theo quy cách",
                        HandlingUnitOperationService.ResolveAttemptKey(site, FgDeliveryKeys.Split(deliverySessionId, plan.LineId, qr, parts)), template, version);
                    if (split.Outputs.Count != parts.Count)
                    {
                        try { HandlingUnitOperationService.Cancel(split.OperationId, "Chứng từ tách không đủ HU mới."); } catch { }
                        throw new InvalidOperationException("Chứng từ tách không đủ HU mới; đã hủy.");
                    }
                    DataTable data = HuLabelData.ForCartons(site, split.OutputQrs);
                    if (!HuOperationPrintFlow.PrintAndPost(site, split, template, data, "tách thùng"))
                        throw new InvalidOperationException("Chưa in xong tem tách: đã hủy chứng từ, thùng gốc giữ nguyên.");
                    return split.Outputs.Select(o => o.QrPayload).ToList();
                },
                (qrs, box, content) =>
                {
                    HandlingUnitOperationDraft merge = HandlingUnitOperationService.DraftMerge(site, qrs,
                        "Ghép thùng khi giao hàng",
                        HandlingUnitOperationService.ResolveAttemptKey(site, FgDeliveryKeys.Merge(deliverySessionId, plan.LineId, qrs)), template, version);
                    if (merge.Outputs.Count != 1)
                    {
                        try { HandlingUnitOperationService.Cancel(merge.OperationId, "Chứng từ ghép không có đúng 1 HU đầu ra."); } catch { }
                        throw new InvalidOperationException("Chứng từ ghép không có đúng 1 HU đầu ra; đã hủy.");
                    }
                    // Chuỗi LOT của RIÊNG thùng này (tem ghép không còn mang tổng của cả dòng giao).
                    var lots = content.GroupBy(p => p.LotNo).ToList();
                    string chain = string.Join(",", lots.Select(g => g.Key + "-" + g.Sum(p => p.Take).ToString("0", CultureInfo.InvariantCulture)));
                    DataTable labelData = lots.Count > 1
                        ? HuLabelData.ForMerge(site, plan.PartNo, chain)
                        : HuLabelData.ForCartons(site, merge.OutputQrs);
                    if (!HuOperationPrintFlow.PrintAndPost(site, merge, template, labelData, "ghép thùng " + box))
                        throw new InvalidOperationException("Chưa in xong tem ghép: đã hủy chứng từ, thùng nguồn giữ nguyên.");
                    Query("MES.usp_FVN_Delivery_RecordHuMerge", cmd =>
                    {
                        cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId;
                        cmd.Parameters.Add("@DeliverySessionLineId", SqlDbType.BigInt).Value = plan.LineId;
                        cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = merge.OperationId;
                        cmd.Parameters.Add("@Chain", SqlDbType.NVarChar, 1000).Value = chain;
                        cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                    });
                    return merge.Outputs[0].QrPayload;
                });
            return string.Join(", ", results);
        }

        /// <summary>
        /// Sổ vòng đời HU thành phẩm theo Site: danh sách HU hiện tại, sự kiện append-only và cạnh nguồn -> đầu ra
        /// của các chứng từ SPLIT/MERGE để màn hình truy vết được toàn bộ lineage.
        /// </summary>
        public static DataSet LoadLifecycle(string site)
        {
            return HuLifecycleService.Load(site, PCTP.Shared.HuDomain.FinishedGood);
        }

        /// <summary>Thùng rảnh do người vận hành quét để thay thùng đề xuất.</summary>
        public static void ReplaceCarton(string site, FgDeliveryLinePlan plan, string missingQr, string newQr)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"SELECT MaterialLotId,PartNo,EffectiveQty FROM MES.vw_FVN_FgCartonBalance
WHERE SiteCode=@Site AND QrPayload=@Qr AND IsFree=1", cn))
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = (newQr ?? string.Empty).Trim();
                new SqlDataAdapter(cmd).Fill(table);
            }
            if (table.Rows.Count != 1 || !string.Equals(Convert.ToString(table.Rows[0]["PartNo"]).Trim(), plan.PartNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Tem quét thay không phải thùng rảnh của mã " + plan.PartNo + ".");
            FgDeliveryHuPlanner.Replace(plan, missingQr, newQr,
                Convert.ToInt64(table.Rows[0]["MaterialLotId"], CultureInfo.InvariantCulture),
                Convert.ToDecimal(table.Rows[0]["EffectiveQty"], CultureInfo.InvariantCulture));
        }

        /// <summary>HU nhiều LOT dùng được cho thành phẩm khi MES.FVN_HandlingUnitFeatureFlag.MULTILOT_HU_MODE là ALLOW_FG hoặc ALLOW.</summary>
        public static bool IsMultiLotAllowedForFg()
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(
                "SELECT TOP (1) FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode = N'MULTILOT_HU_MODE'", cn))
            {
                cn.Open();
                string value = Convert.ToString(cmd.ExecuteScalar(), CultureInfo.InvariantCulture);
                return string.Equals(value, "ALLOW_FG", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(value, "ALLOW", StringComparison.OrdinalIgnoreCase);
            }
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
            {
                bind(cmd);
                new SqlDataAdapter(cmd).Fill(result);
            }
            return result;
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
