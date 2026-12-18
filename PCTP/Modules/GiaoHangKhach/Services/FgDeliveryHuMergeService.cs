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
            LotAllocationService.DemandLayoutSchema();
            List<List<CartonPiece>> boxes = CartonLayout.Build(FgDeliveryHuPlanner.Pieces(plan), plan.PackQty.Value);

            var results = CartonLayout.ExecuteByLot(boxes,
                (qr, parts) =>
                {
                    HandlingUnitOperationDraft split = HandlingUnitOperationService.DraftSplitByLot(site, qr, parts,
                        "Giao hàng: tách thùng theo quy cách", Guid.NewGuid().ToString("N"), template, version);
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
                        "Ghép thùng khi giao hàng", Guid.NewGuid().ToString("N"), template, version);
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
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", nameof(site));
            var data = new DataSet();
            const string sql = @"
SELECT v.HandlingUnitId,v.QrPayload,v.ContainerCode,v.HandlingUnitStatus,v.LifecycleState,
       v.StateChangedAtUtc,v.PartNo,v.LotCount,v.EffectiveQty,
       STUFF
       (
           (
               SELECT N', '+x.LotNo
               FROM
               (
                   SELECT DISTINCT ml.LotNo
                   FROM MES.FVN_HandlingUnitContent c
                   JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                   WHERE c.HandlingUnitId=v.HandlingUnitId AND ml.LotType='FG'
               ) x
               ORDER BY x.LotNo
               FOR XML PATH(N''),TYPE
           ).value('.','nvarchar(max)'),1,2,N''
       ) AS LotChain
FROM MES.vw_FVN_HandlingUnitCurrent v
WHERE v.SiteCode=@SiteCode AND v.HandlingUnitType='BOX'
  AND EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitContent c
      JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
      WHERE c.HandlingUnitId=v.HandlingUnitId AND ml.LotType='FG'
  )
ORDER BY v.HandlingUnitId DESC;

SELECT e.LifecycleEventId,e.HandlingUnitId,h.QrPayload,e.EventType,e.FromState,e.ToState,
       e.QuantityBefore,e.QuantityAfter,e.OperationId,e.ActorCode,e.OccurredAtUtc
FROM MES.FVN_HandlingUnitLifecycleEvent e
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=e.HandlingUnitId
WHERE h.SiteCode=@SiteCode
  AND EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitContent c
      JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
      WHERE c.HandlingUnitId=h.HandlingUnitId AND ml.LotType='FG'
  )
ORDER BY e.OccurredAtUtc DESC,e.LifecycleEventId DESC;

SELECT DISTINCT s.HandlingUnitId AS SourceHandlingUnitId,sh.QrPayload AS SourceQr,
       o.HandlingUnitId AS OutputHandlingUnitId,oh.QrPayload AS OutputQr
FROM MES.FVN_HandlingUnitOperation op
JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=op.OperationId AND s.LineRole='SOURCE'
JOIN MES.FVN_HandlingUnitOperationLine o ON o.OperationId=op.OperationId AND o.LineRole='OUTPUT'
JOIN MES.FVN_HandlingUnit sh ON sh.HandlingUnitId=s.HandlingUnitId
JOIN MES.FVN_HandlingUnit oh ON oh.HandlingUnitId=o.HandlingUnitId
WHERE op.SiteCode=@SiteCode
  AND
  (
      EXISTS
      (
          SELECT 1 FROM MES.FVN_HandlingUnitContent c
          JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
          WHERE c.HandlingUnitId=s.HandlingUnitId AND ml.LotType='FG'
      )
      OR EXISTS
      (
          SELECT 1 FROM MES.FVN_HandlingUnitContent c
          JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
          WHERE c.HandlingUnitId=o.HandlingUnitId AND ml.LotType='FG'
      )
  )
ORDER BY SourceHandlingUnitId,OutputHandlingUnitId;";
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(sql, cn) { CommandType = CommandType.Text, CommandTimeout = 90 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(data);
            }
            if (data.Tables.Count != 3)
                throw new InvalidOperationException("Không tải đủ ba tập dữ liệu sổ HU, sự kiện và lineage thành phẩm.");
            data.Tables[0].TableName = "HUs";
            data.Tables[1].TableName = "Events";
            data.Tables[2].TableName = "Lineage";
            return data;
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
                cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, 120).Value = (newQr ?? string.Empty).Trim();
                new SqlDataAdapter(cmd).Fill(table);
            }
            if (table.Rows.Count != 1 || !string.Equals(Convert.ToString(table.Rows[0]["PartNo"]).Trim(), plan.PartNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Tem quét thay không phải thùng rảnh của mã " + plan.PartNo + ".");
            FgDeliveryHuPlanner.Replace(plan, missingQr, newQr,
                Convert.ToInt64(table.Rows[0]["MaterialLotId"], CultureInfo.InvariantCulture),
                Convert.ToDecimal(table.Rows[0]["EffectiveQty"], CultureInfo.InvariantCulture));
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
