using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Xml.Linq;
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

        /// <summary>Một thùng giao của lần Hoàn tất đang dở. Sources null = dùng thẳng thùng <see cref="Qr"/>.</summary>
        private sealed class ResultBox
        {
            public string Qr;
            public IList<string> Sources;
            public long OperationId;   // chứng từ ghép đã in tem, chờ ghi sổ
        }

        /// <summary>Cách chia đã tách xong của từng kế hoạch: bấm Hoàn tất lại thì làm tiếp, không chia lại, không in lại.</summary>
        private static readonly Dictionary<long, List<ResultBox>> PendingFinish = new Dictionary<long, List<ResultBox>>();

        /// <summary>
        /// Kế hoạch đã quét đủ: chia thùng theo quy cách (<see cref="CartonLayout"/>). Thùng nguyên dùng thẳng, thùng lẻ mới ghép.
        /// Trả QR từng thùng giao, cách nhau bằng xuống dòng. Nguyên khối (migration 429): mỗi chứng từ tách ghi sổ cùng lúc với
        /// chuyển giữ sang thùng mới; mọi chứng từ ghép, kết quả và LINKED được ghi trong MỘT giao dịch. Lỗi giữa chừng: bấm lại để làm tiếp.
        /// </summary>
        public static string Finish(long planId, string site, string mergeTemplateCode, string mergeTemplateVersion,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            if (printAndConfirm == null) throw new ArgumentNullException("printAndConfirm");
            DemandLayoutSchema();
            DemandAtomicFinishSchema();
            string key = "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture);
            string reason = "Theo kế hoạch cấp phát LOT #" + planId.ToString(CultureInfo.InvariantCulture);

            List<ResultBox> pending;
            if (!PendingFinish.TryGetValue(planId, out pending) || pending.Any(b => b.OperationId > 0 && !IsUsableOperation(b.OperationId)))
            {
                PendingFinish.Remove(planId);
                pending = SplitForResult(planId, site, key, reason, mergeTemplateCode, mergeTemplateVersion, printAndConfirm);
                PendingFinish[planId] = pending;
            }

            for (int i = 0; i < pending.Count; i++)
            {
                ResultBox box = pending[i];
                if (box.Sources == null || box.OperationId > 0) continue;
                HandlingUnitOperationDraft merge = HandlingUnitOperationService.DraftMerge(site, box.Sources, "Ghép " + reason,
                    key + "-MERGE-" + (i + 1).ToString(CultureInfo.InvariantCulture), mergeTemplateCode, mergeTemplateVersion);
                Print(merge, 1, printAndConfirm);
                box.OperationId = merge.OperationId;
            }
            return string.Join(Environment.NewLine, FinalizePlan(planId, pending));
        }

        /// <summary>Tách (nếu cần) và trả danh sách thùng giao. Bản nháp dở của lần trước (đã đóng ứng dụng) bị hủy rồi làm lại.</summary>
        private static List<ResultBox> SplitForResult(long planId, string site, string key, string reason, string template, string version,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            CancelOpenDrafts(planId, "Làm lại bước Hoàn tất kế hoạch LOT.");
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
            RequirePostPackRule(planId, boxes);

            var merges = new Dictionary<int, IList<string>>();
            List<string> results = CartonLayout.Execute(boxes,
                (qr, parts) => SplitAndKeepHold(planId, HandlingUnitOperationService.DraftSplit(site, qr, parts, "Tách " + reason,
                    key + "-SPLIT-" + qr, template, version), parts.Count, printAndConfirm),
                (qrs, box, content) => { merges[box] = qrs; return string.Empty; });
            return results.Select((qr, i) => merges.ContainsKey(i + 1)
                ? new ResultBox { Sources = merges[i + 1] }
                : new ResultBox { Qr = qr }).ToList();
        }

        private static IList<string> SplitAndKeepHold(long planId, HandlingUnitOperationDraft draft, int outputs,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            Print(draft, outputs, printAndConfirm);
            HandlingUnitOperationService.DemandConfirmPermission(draft.OperationId);
            Execute("MES.usp_FVN_LotPlan_PostSplit", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = draft.OperationId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
            return draft.Outputs.Select(o => o.QrPayload).ToList();
        }

        private static List<string> FinalizePlan(long planId, IList<ResultBox> boxes)
        {
            foreach (ResultBox b in boxes.Where(x => x.OperationId > 0))
                HandlingUnitOperationService.DemandConfirmPermission(b.OperationId);
            string xml = new XElement("boxes", boxes.Select((b, i) => new XElement("b",
                new XAttribute("no", i + 1),
                b.OperationId > 0 ? new XAttribute("op", b.OperationId) : new XAttribute("qr", b.Qr)))).ToString(SaveOptions.DisableFormatting);

            var sets = new DataSet();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotPlan_Finalize", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 180 })
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@Boxes", SqlDbType.Xml).Value = xml;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(sets);
            }
            PendingFinish.Remove(planId);
            // Proc Post và Link cũng trả bảng; bảng kết quả là bảng có cột BoxNo.
            DataTable result = sets.Tables.Cast<DataTable>().Last(x => x.Columns.Contains("BoxNo"));
            return result.Rows.Cast<DataRow>().Select(r => Convert.ToString(r["ResultQr"], CultureInfo.InvariantCulture)).ToList();
        }

        private static bool IsUsableOperation(long operationId)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT OperationStatus FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = operationId;
                cn.Open();
                string status = Convert.ToString(cmd.ExecuteScalar(), CultureInfo.InvariantCulture).Trim();
                return status == "DRAFT" || status == "POSTED";
            }
        }

        private static void CancelOpenDrafts(long planId, string why)
        {
            var ids = new List<long>();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(
                "SELECT OperationId FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT' AND IdempotencyKey LIKE @Prefix", cn))
            {
                cmd.Parameters.Add("@Prefix", SqlDbType.NVarChar, 80).Value = "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture) + "-%";
                cn.Open();
                using (SqlDataReader r = cmd.ExecuteReader())
                    while (r.Read()) ids.Add(r.GetInt64(0));
            }
            foreach (long id in ids) HandlingUnitOperationService.Cancel(id, why);
        }

        /// <summary>
        /// Kiểm ghép theo đúng quy cách mà SQL Post dùng (linh kiện: FVN_ComponentPackSpec), trước khi tách / in tem. Nếu lệch với
        /// quy cách của C# (FVN_PackagingSpec) thì Post sẽ từ chối sau khi đã in.
        /// </summary>
        private static void RequirePostPackRule(long planId, IList<List<CartonPiece>> boxes)
        {
            List<List<CartonPiece>> merged = boxes.Where(b => b.Count > 1).ToList();
            if (merged.Count == 0) return;
            object value;
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"SELECT CASE WHEN p.Kind='FG'
    THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0) FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=p.SiteCode AND ic.Code=p.PartNo)
    ELSE (SELECT MAX(s.PackQty) FROM MES.FVN_ComponentPackSpec s WHERE s.SiteCode=p.SiteCode AND s.PartNo=p.PartNo AND s.IsActive=1) END
FROM MES.FVN_LotPlan p WHERE p.LotPlanId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = planId;
                cn.Open();
                value = cmd.ExecuteScalar();
            }
            decimal pack = value == null || value == DBNull.Value ? 0m : Convert.ToDecimal(value, CultureInfo.InvariantCulture);
            if (pack <= 0m || merged.Any(b => b.Sum(p => p.Take) > pack
                || (b.Select(p => p.LotNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() == 1 && b.Any(p => p.Take >= pack))))
                throw new InvalidOperationException("Quy cách dùng khi ghi sổ ghép (" + (pack <= 0m ? "chưa khai báo" : pack.ToString("0.######", CultureInfo.InvariantCulture))
                    + ") không khớp cách chia thùng. Kiểm quy cách đóng gói của mã hàng. Chưa tách / ghép thêm gì.");
        }

        private static void DemandAtomicFinishSchema()
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('426','429')", cn))
            {
                cn.Open();
                if (Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture) != 2)
                    throw new InvalidOperationException("CSDL chưa có đủ migration 426 và 429 nên chưa hoàn tất kế hoạch được. Chưa tách / ghép gì.");
            }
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

        private static void Print(HandlingUnitOperationDraft draft, int outputs, Func<HandlingUnitOperationDraft, bool> printAndConfirm)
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
                throw new InvalidOperationException("Chưa in xong tem: đã hủy chứng từ này. Bấm Hoàn tất lại để làm tiếp.");
            }
        }

        public static void Cancel(long planId)
        {
            Query("MES.usp_FVN_LotPlan_Cancel", cmd => cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId);
            PendingFinish.Remove(planId);
            try { CancelOpenDrafts(planId, "Kế hoạch LOT đã hủy."); }
            catch (Exception ex)
            {
                throw new InvalidOperationException("Đã hủy kế hoạch nhưng còn chứng từ nháp chưa hủy được: " + ex.Message, ex);
            }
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

        /// <summary>Chạy proc bỏ qua các bảng trả về; lỗi ở bất kỳ bước nào vẫn được ném.</summary>
        private static void Execute(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
            {
                bind(cmd);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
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
