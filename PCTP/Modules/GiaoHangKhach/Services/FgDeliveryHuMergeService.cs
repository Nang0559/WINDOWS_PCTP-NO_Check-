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
        public static DataTable LoadPicks(Guid deliverySessionId)
        {
            return Query("MES.usp_FVN_Delivery_FgCombinePicks", cmd =>
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId);
        }

        /// <summary>Làm một dòng giao. Ném lỗi (đã hủy chứng từ đang mở) nếu không in đạt; trả mã QR HU ghép mới.</summary>
        public static string ExecuteLine(string site, Guid deliverySessionId, FgDeliveryLinePlan plan)
        {
            if (plan == null) throw new ArgumentNullException("plan");
            string problem = FgDeliveryHuPlanner.Problem(plan, HandlingUnitOperationService.IsMultiLotEnabled());
            if (problem != null) throw new InvalidOperationException(problem);

            string template = TachLotPrintService.IsYmvnPart(site, plan.PartNo) ? "GHEPLOT_YMVN" : "GHEPLOT";
            string version = LabelLayoutStore.GetVersion(template);
            var mergeSources = plan.Wholes.Select(p => p.Qr).ToList();

            // 1) Tách thật từng thùng chỉ lấy một phần: [lấy, còn lại] -> hai HU mới; phần "lấy" đi ghép, phần "còn lại" về kho.
            foreach (FgDeliveryPick pick in plan.Splits)
            {
                HandlingUnitOperationDraft split = HandlingUnitOperationService.DraftSplit(site, pick.Qr,
                    new List<decimal> { pick.Take, pick.Rest }, "Giao hàng: tách thùng lấy đúng số lượng cần ghép",
                    Guid.NewGuid().ToString("N"), template, version);
                if (split.Outputs.Count != 2)
                {
                    try { HandlingUnitOperationService.Cancel(split.OperationId, "Chứng từ tách không đủ 2 HU mới."); } catch { }
                    throw new InvalidOperationException("Chứng từ tách thùng LOT " + pick.LotNo + " không đủ 2 HU mới; đã hủy.");
                }
                DataTable data = HuLabelData.ForCartons(site, split.OutputQrs);
                if (!HuOperationPrintFlow.PrintAndPost(site, split, template, data, "tách thùng LOT " + pick.LotNo))
                    throw new InvalidOperationException("Chưa in xong tem tách thùng LOT " + pick.LotNo + ": đã hủy chứng từ, thùng gốc giữ nguyên. Làm lại từ KIỂM TRA GHÉP LOT.");
                mergeSources.Add(split.Outputs[0].QrPayload);
            }

            // 2) Ghép nguyên các thùng thành một HU nhiều LOT mới.
            if (mergeSources.Count < 2) throw new InvalidOperationException(plan.Mh + ": cần ít nhất 2 thùng để ghép.");
            DataTable labelData = HuLabelData.ForMerge(site, plan.PartNo, plan.Chain);
            HandlingUnitOperationDraft merge = HandlingUnitOperationService.DraftMerge(site, mergeSources,
                "Ghép LOT khi giao hàng", Guid.NewGuid().ToString("N"), template, version);
            if (merge.Outputs.Count != 1)
            {
                try { HandlingUnitOperationService.Cancel(merge.OperationId, "Chứng từ ghép không có đúng 1 HU đầu ra."); } catch { }
                throw new InvalidOperationException("Chứng từ ghép không có đúng 1 HU đầu ra; đã hủy, thùng nguồn giữ nguyên.");
            }
            if (!HuOperationPrintFlow.PrintAndPost(site, merge, template, labelData, "ghép LOT"))
                throw new InvalidOperationException("Chưa in xong tem ghép: đã hủy chứng từ, thùng nguồn giữ nguyên.");

            Query("MES.usp_FVN_Delivery_RecordHuMerge", cmd =>
            {
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId;
                cmd.Parameters.Add("@DeliverySessionLineId", SqlDbType.BigInt).Value = plan.LineId;
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = merge.OperationId;
                cmd.Parameters.Add("@Chain", SqlDbType.NVarChar, 1000).Value = plan.Chain;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
            return merge.Outputs[0].QrPayload;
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
