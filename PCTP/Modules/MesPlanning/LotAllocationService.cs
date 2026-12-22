using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Quản lý theo LOT, tem là sổ phát hành (migration 357). Dùng chung cho LINH KIỆN (COMPONENT) và THÀNH PHẨM (FG).
    /// Luồng: Create (FIFO theo LOT) → ScanStrict (lấy thùng BẤT KỲ của LOT đến lượt; thùng lớn hơn phần cần thì tách, phần dư in tem mới)
    /// → Finish (đủ SL: 1 thùng dùng thẳng, nhiều thùng/LOT thì chứng từ MERGE ra một HU mới có LabelId mới, QR v3 liệt kê từng LOT). Tách/ghép đi chứng từ HU chung.
    /// In tem là việc của giao diện: truyền vào <c>printAndConfirm</c> (true = đã in xong và người vận hành xác nhận).
    /// </summary>
    public static class LotAllocationService
    {
        public static DataTable CreatePlan(string site, string kind, string partNo, decimal requiredQty, string demandSource,
            string demandRef, decimal? packQty, string idempotencyKey)
        {
            return Query("MES.usp_FVN_LotPlan_Create", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Kind", SqlDbType.VarChar, 12).Value = kind;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                cmd.Parameters.Add("@RequiredQty", SqlDbType.Decimal).Value = requiredQty;
                cmd.Parameters.Add("@DemandSource", SqlDbType.VarChar, 24).Value = demandSource;
                cmd.Parameters.Add("@DemandRef", SqlDbType.NVarChar, 120).Value = (object)demandRef ?? DBNull.Value;
                cmd.Parameters.Add("@PackQty", SqlDbType.Decimal).Value = packQty.HasValue ? (object)packQty.Value : DBNull.Value;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
            });
        }

        public static DataRow CheckScan(long planId, string qr)
        {
            DataTable t = Query("MES.usp_FVN_LotPlan_CheckScan", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qr ?? string.Empty;
            });
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không nhận được kết quả kiểm tra tem.");
            return t.Rows[0];
        }

        public static void RecordScan(long planId, string qr)
        {
            Query("MES.usp_FVN_LotPlan_RecordScan", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qr;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>
        /// Quét một thùng vào kế hoạch theo quy tắc CHẶT. Trả QR thùng thực sự được ghi nhận (QR gốc nếu thùng vừa đủ, QR tem tách mới nếu phải tách).
        /// Ném lỗi nếu REJECT hoặc người vận hành không xác nhận in tem tách (chứng từ bị hủy, thùng nguồn giữ nguyên).
        /// </summary>
        public static string ScanStrict(long planId, string site, string qr, string splitTemplateCode, string splitTemplateVersion,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            if (printAndConfirm == null) throw new ArgumentNullException("printAndConfirm");
            RejectMultiLotHu(site, qr);
            DataRow check = CheckScan(planId, qr);
            LotScanDecision decision = LotPlanRules.Parse(Convert.ToString(check["Decision"], CultureInfo.InvariantCulture));
            if (decision == LotScanDecision.Reject)
                throw new InvalidOperationException(Convert.ToString(check["Reason"], CultureInfo.InvariantCulture));
            if (decision == LotScanDecision.Ok) { RecordScan(planId, qr); return qr; }

            decimal avail = Convert.ToDecimal(check["AvailQty"], CultureInfo.InvariantCulture);
            decimal take = Convert.ToDecimal(check["TakeQty"], CultureInfo.InvariantCulture);
            IList<decimal> parts = LotPlanRules.SplitParts(avail, take);
            HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftSplit(site, qr, parts,
                "Tách theo kế hoạch cấp phát LOT #" + planId.ToString(CultureInfo.InvariantCulture),
                "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture) + "-SPLIT-" + qr, splitTemplateCode, splitTemplateVersion);
            if (draft.Outputs.Count != parts.Count)
            {
                HandlingUnitOperationService.Cancel(draft.OperationId, "Chứng từ tách không đủ số thùng đầu ra.");
                throw new InvalidOperationException("Chứng từ tách không đúng số thùng đầu ra; đã hủy, thùng nguồn giữ nguyên.");
            }
            bool printed;
            try { printed = printAndConfirm(draft); }
            catch { SafeCancel(draft.OperationId, "In tem tách lỗi."); throw; }
            if (!printed)
            {
                SafeCancel(draft.OperationId, "Tem tách chưa in xong.");
                throw new InvalidOperationException("Chưa in xong tem tách: đã hủy chứng từ, thùng nguồn giữ nguyên.");
            }
            HandlingUnitOperationService.Post(draft.OperationId);
            string takeQr = draft.Outputs[0].QrPayload;   // phần lấy luôn là đầu ra đầu tiên
            RecordScan(planId, takeQr);
            return takeQr;
        }

        /// <summary>
        /// Kế hoạch cấp phát LOT làm việc theo từng dòng LOT, mỗi lần quét ghi MỘT LOT của thùng. HU nhiều LOT (A20+B30) có nhiều dòng LOT
        /// cho cùng một QR nên quét thẳng vào kế hoạch sẽ ghi sai (chỉ một LOT được tính, LOT còn lại đi theo thùng khi tách/ghép mà không
        /// nằm trong kế hoạch). Chặn tại đây cho tới khi CheckScan/RecordScan hỗ trợ theo từng dòng LOT; hướng dùng: tách HU theo LOT trước.
        /// </summary>
        private static void RejectMultiLotHu(string site, string qr)
        {
            DataTable lots;
            try { lots = HandlingUnitOperationService.LoadLotContents(site, qr); }
            catch (InvalidOperationException) { return; }   // QR không phải HU hợp lệ: để CheckScan trả lý do REJECT chuẩn
            if (lots != null && lots.Rows.Count > 1)
                throw new InvalidOperationException("Thùng " + qr + " chứa " + lots.Rows.Count + " LOT. Kế hoạch cấp phát LOT chưa nhận thùng nhiều LOT; "
                    + "hãy tách thùng theo từng LOT (màn hình tách tem) rồi quét tem mới. Chưa ghi nhận gì vào kế hoạch.");
        }

        /// <summary>
        /// Kế hoạch đã quét đủ: chia thùng theo quy cách (<see cref="CartonLayout"/>). Thùng nguyên dùng thẳng, thùng lẻ mới ghép.
        /// Trả QR từng thùng giao, cách nhau bằng xuống dòng. Lỗi giữa chừng: các thùng đã ghi sổ vẫn hợp lệ, hủy kế hoạch và lập lại cho phần còn lại.
        /// </summary>
        public static string Finish(long planId, string site, string mergeTemplateCode, string mergeTemplateVersion,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            if (printAndConfirm == null) throw new ArgumentNullException("printAndConfirm");
            DemandLayoutSchema();
            DataTable sources = Query("MES.usp_FVN_LotPlan_Complete", cmd => cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId);
            List<CartonPiece> pieces = sources.Rows.Cast<DataRow>().Select(r =>
            {
                decimal qty = Convert.ToDecimal(r["Quantity"], CultureInfo.InvariantCulture);
                return new CartonPiece
                {
                    Qr = Convert.ToString(r["QrPayload"], CultureInfo.InvariantCulture),
                    LotNo = Convert.ToString(r["LotNo"], CultureInfo.InvariantCulture),
                    Take = qty, OnHand = qty
                };
            }).ToList();
            if (pieces.Count == 0) throw new InvalidOperationException("Kế hoạch không có thùng nào.");

            decimal pack = PackQty(planId);
            List<List<CartonPiece>> boxes = CartonLayout.Build(pieces, pack);
            // Phần đã tách lúc quét là thùng lẻ độc lập; phải truy về thùng gốc, nếu không "lấy thùng nguyên để bù" lọt qua. Kiểm trước khi in tem.
            RequireNoWholeCartonTopUp(planId, boxes, pack);
            string key = "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture);
            string reason = "Theo kế hoạch cấp phát LOT #" + planId.ToString(CultureInfo.InvariantCulture);
            List<string> results = CartonLayout.Execute(boxes,
                (qr, parts) => PrintAndPost(HandlingUnitOperationService.DraftSplit(site, qr, parts, "Tách " + reason,
                    key + "-SPLIT-" + qr, mergeTemplateCode, mergeTemplateVersion), parts.Count, printAndConfirm),
                (qrs, box, content) => PrintAndPost(HandlingUnitOperationService.DraftMerge(site, qrs, "Ghép " + reason,
                    key + "-MERGE-" + box.ToString(CultureInfo.InvariantCulture), mergeTemplateCode, mergeTemplateVersion), 1, printAndConfirm)[0]);

            for (int i = 0; i < results.Count; i++)
            {
                int no = i + 1; string qr = results[i];
                Query("MES.usp_FVN_LotPlan_AddResult", cmd =>
                {
                    cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                    cmd.Parameters.Add("@BoxNo", SqlDbType.Int).Value = no;
                    cmd.Parameters.Add("@ResultQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qr;
                });
            }
            Query("MES.usp_FVN_LotPlan_Link", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@ResultQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = results[0];
            });
            return string.Join(Environment.NewLine, results);
        }

        /// <summary>Chặn sớm nếu CSDL chưa có migration 365 (nếu không sẽ lỗi sau khi đã in tem).</summary>
        public static void DemandLayoutSchema()
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion='365'", cn))
            {
                cn.Open();
                if (Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture) == 0)
                    throw new InvalidOperationException("CSDL chưa chạy migration 365 nên chưa chia thùng theo quy cách được. Chưa tách / ghép gì.");
            }
        }

        /// <summary>
        /// Cùng LOT trong một thùng giao chỉ được ghép các thùng lẻ. Số trong thùng được tính TRƯỚC khi tách theo kế hoạch này
        /// (SL của HU nguồn trong chứng từ SPLIT LOTPLAN-&lt;id&gt;-SPLIT-*), nên phần lấy từ thùng nguyên vẫn bị coi là thùng nguyên.
        /// </summary>
        private static void RequireNoWholeCartonTopUp(long planId, IList<List<CartonPiece>> boxes, decimal pack)
        {
            var origin = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"SELECT h.QrPayload, MAX(srcLine.Quantity) AS OriginQty
FROM MES.FVN_HandlingUnitOperation sp
JOIN MES.FVN_HandlingUnitOperationLine o ON o.OperationId=sp.OperationId AND o.LineRole='OUTPUT'
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=o.HandlingUnitId
JOIN MES.FVN_HandlingUnitOperationLine srcLine ON srcLine.OperationId=sp.OperationId AND srcLine.LineRole='SOURCE' AND srcLine.MaterialLotId=o.MaterialLotId
WHERE sp.OperationType='SPLIT' AND sp.OperationStatus='POSTED' AND sp.IdempotencyKey LIKE @Prefix
GROUP BY h.QrPayload", cn))
            {
                cmd.Parameters.Add("@Prefix", SqlDbType.NVarChar, 80).Value = "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture) + "-SPLIT-%";
                cn.Open();
                using (SqlDataReader r = cmd.ExecuteReader())
                    while (r.Read()) origin[Convert.ToString(r[0], CultureInfo.InvariantCulture).Trim()] = Convert.ToDecimal(r[1], CultureInfo.InvariantCulture);
            }
            foreach (List<CartonPiece> box in boxes)
                foreach (var sameLot in box.GroupBy(p => p.LotNo, StringComparer.OrdinalIgnoreCase))
                {
                    List<CartonPiece> parts = sameLot.GroupBy(p => p.Qr.Trim(), StringComparer.OrdinalIgnoreCase).Select(g => g.First()).ToList();
                    if (parts.Count < 2) continue;
                    string problem = CartonMergeRules.CheckSameLot(sameLot.Key, pack,
                        parts.Select(p => { decimal o; return origin.TryGetValue(p.Qr.Trim(), out o) ? o : p.OnHand; }));
                    if (problem != null) throw new InvalidOperationException(problem + " Chưa in/tách thêm gì ở bước chia thùng.");
                }
        }

        private static decimal PackQty(long planId)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"SELECT CASE WHEN p.Kind='FG'
    THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0) FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=p.SiteCode AND ic.Code=p.PartNo)
    ELSE (SELECT TOP(1) CONVERT(decimal(18,3),s.UnitsPerCarton)
          FROM MES.FVN_PackagingSpec s
          WHERE s.SiteCode=p.SiteCode AND s.PartNo=p.PartNo AND s.LabelCategory='COMPONENT' AND s.IsActive=1
            AND s.EffectiveFromUtc<=SYSUTCDATETIME() AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
          ORDER BY s.EffectiveFromUtc DESC,s.PackagingSpecId DESC) END
FROM MES.FVN_LotPlan p WHERE p.LotPlanId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planId;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Mã hàng chưa khai báo quy cách đóng gói nên không thể chia thùng.");
                return Convert.ToDecimal(value, CultureInfo.InvariantCulture);
            }
        }

        private static IList<string> PrintAndPost(HandlingUnitOperationDraft draft, int outputs,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            if (draft.Outputs.Count != outputs)
            {
                SafeCancel(draft.OperationId, "Chứng từ không đúng số thùng đầu ra.");
                throw new InvalidOperationException("Chứng từ không đúng số thùng đầu ra; đã hủy, thùng nguồn giữ nguyên.");
            }
            bool printed;
            try { printed = printAndConfirm(draft); }
            catch { SafeCancel(draft.OperationId, "In tem lỗi."); throw; }
            if (!printed)
            {
                SafeCancel(draft.OperationId, "Tem chưa in xong.");
                throw new InvalidOperationException("Chưa in xong tem: đã hủy chứng từ này. Hủy kế hoạch và lập lại cho phần còn lại.");
            }
            HandlingUnitOperationService.Post(draft.OperationId);
            return draft.Outputs.Select(o => o.QrPayload).ToList();
        }

        public static void Cancel(long planId)
        {
            Query("MES.usp_FVN_LotPlan_Cancel", cmd => cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId);
        }

        /// <summary>Sổ phát hành tem theo LOT (đã phát / hiệu lực / thay thế / SL trên tem hiệu lực / SL đang giữ trong kế hoạch).</summary>
        public static DataTable LabelLedger(string site, string partNo)
        {
            var t = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(
                "SELECT * FROM MES.vw_FVN_LotLabelLedger WHERE SiteCode=@Site AND (@Part IS NULL OR PartNo=@Part) ORDER BY PartNo,LotNo", cn))
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();
                new SqlDataAdapter(cmd).Fill(t);
            }
            return t;
        }

        private static void SafeCancel(long operationId, string reason)
        {
            try { HandlingUnitOperationService.Cancel(operationId, reason); } catch { /* giữ lỗi gốc */ }
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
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
