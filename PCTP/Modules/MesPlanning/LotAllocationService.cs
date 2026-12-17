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
    /// → Finish (đủ SL: 1 thùng dùng thẳng, nhiều thùng/LOT thì chứng từ MERGE ra tem ghép GH-...). Tách/ghép đi chứng từ HU chung.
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
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 120).Value = qr ?? string.Empty;
            });
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không nhận được kết quả kiểm tra tem.");
            return t.Rows[0];
        }

        public static void RecordScan(long planId, string qr)
        {
            Query("MES.usp_FVN_LotPlan_RecordScan", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 120).Value = qr;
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
        /// Kế hoạch đã quét đủ: một thùng thì dùng thẳng; nhiều thùng thì MERGE ra tem ghép (mã lô ghép GH-...). Trả QR kết quả.
        /// </summary>
        public static string Finish(long planId, string site, string mergeTemplateCode, string mergeTemplateVersion,
            Func<HandlingUnitOperationDraft, bool> printAndConfirm)
        {
            DataTable sources = Query("MES.usp_FVN_LotPlan_Complete", cmd => cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId);
            List<string> qrs = sources.Rows.Cast<DataRow>().Select(r => Convert.ToString(r["QrPayload"], CultureInfo.InvariantCulture)).ToList();
            if (qrs.Count == 0) throw new InvalidOperationException("Kế hoạch không có thùng nào.");
            string result = qrs[0];
            if (LotPlanRules.NeedsMerge(qrs.Count))
            {
                if (printAndConfirm == null) throw new ArgumentNullException("printAndConfirm");
                HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftMerge(site, qrs,
                    "Ghép theo kế hoạch cấp phát LOT #" + planId.ToString(CultureInfo.InvariantCulture),
                    "LOTPLAN-" + planId.ToString(CultureInfo.InvariantCulture) + "-MERGE", mergeTemplateCode, mergeTemplateVersion);
                if (draft.Outputs.Count != 1)
                {
                    SafeCancel(draft.OperationId, "Chứng từ ghép không có đúng 1 thùng đầu ra.");
                    throw new InvalidOperationException("Chứng từ ghép không có đúng 1 thùng đầu ra; đã hủy, thùng nguồn giữ nguyên.");
                }
                bool printed;
                try { printed = printAndConfirm(draft); }
                catch { SafeCancel(draft.OperationId, "In tem ghép lỗi."); throw; }
                if (!printed)
                {
                    SafeCancel(draft.OperationId, "Tem ghép chưa in xong.");
                    throw new InvalidOperationException("Chưa in xong tem ghép: đã hủy chứng từ, thùng nguồn giữ nguyên.");
                }
                HandlingUnitOperationService.Post(draft.OperationId);
                result = draft.Outputs[0].QrPayload;
            }
            Query("MES.usp_FVN_LotPlan_Link", cmd =>
            {
                cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId;
                cmd.Parameters.Add("@ResultQr", SqlDbType.NVarChar, 120).Value = result;
            });
            return result;
        }

        public static void Cancel(long planId)
        {
            Query("MES.usp_FVN_LotPlan_Cancel", cmd => cmd.Parameters.Add("@LotPlanId", SqlDbType.BigInt).Value = planId);
        }

        /// <summary>Sổ phát hành tem theo LOT (đã phát / hiệu lực / thay thế / SL trên tem hiệu lực / SL đang giữ trong kế hoạch).</summary>
        public static DataTable TemLedger(string site, string partNo)
        {
            var t = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(
                "SELECT * FROM MES.vw_FVN_LotTemLedger WHERE SiteCode=@Site AND (@Part IS NULL OR PartNo=@Part) ORDER BY PartNo,LotNo", cn))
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
