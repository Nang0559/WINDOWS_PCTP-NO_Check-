using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Domain.Entities;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Tách thùng thành phẩm THẬT (tạo HU + QR mới) và chứng từ ghép LOT khi giao hàng (migration 290).
    /// Chỉ mức thùng; không tách / ghép pallet.
    /// </summary>
    public static class FgCartonService
    {

        public static bool IsCartonQr(string raw)
        {
            return PCTP.Shared.QrKindRegistry.Is(raw, PCTP.Shared.QrKind.FinishedGood);
        }

        /// <summary>Thông tin thùng (SL hiệu lực sau các lần tách, có tách được không). null nếu QR không phải thùng của Site.</summary>
        public static DataRow GetCarton(string site, string qr)
        {
            DataTable t = Query("MES.usp_FVN_FgHU_Get", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@QrPayload", qr.Trim());
            });
            return t.Rows.Count == 0 ? null : t.Rows[0];
        }

        /// <summary>
        /// ĐƯỜNG CŨ (giữ QR gốc cho phần 1) - không dùng cho nghiệp vụ mới. Tách thùng thành phẩm đi qua
        /// HandlingUnitOperationService.DraftSplit / Post (chứng từ HU chung, mọi phần là HU mới). DB chặn đường này khi Phase 1 ACTIVE.
        /// </summary>
        [Obsolete("Dùng HandlingUnitOperationService.DraftSplit / Post (chứng từ HU chung).")]
        public static DataTable SplitCarton(string site, string sourceQr, IList<int> parts, string reason, string idempotencyKey)
        {
            // Không còn nơi nào gọi hàm này; chặn sớm ở C# để không ai vô tình quay lại đường cũ (giữ QR gốc cho phần 1, không có số tem kế tiếp).
            if (PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsPhase1Active() || PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsMultiLotEnabled())
                throw new InvalidOperationException("Đường tách thùng thành phẩm cũ đã ngừng: dùng chứng từ HU (DraftSplit/Post). Tem gốc bị RETIRED, mọi phần là HU mới.");
            if (parts == null || parts.Count < 2 || parts.Any(p => p <= 0))
                throw new InvalidOperationException("Cần 2-3 phần có số lượng nguyên dương.");
            return Query("MES.usp_FVN_FgHU_SplitMulti", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@SourceQrPayload", sourceQr.Trim());
                cmd.Parameters.AddWithValue("@QuantityList", string.Join(";", parts.Select(p => p.ToString(System.Globalization.CultureInfo.InvariantCulture))));
                cmd.Parameters.AddWithValue("@Reason", reason);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
                cmd.Parameters.AddWithValue("@IdempotencyKey", idempotencyKey);
            });
        }

        /// <summary>Dữ liệu in 11 cột (như GHEPLOT), QRCODE = QR thùng để quét giao theo thùng.</summary>
        public static DataTable LabelData(string site, IEnumerable<string> qrs)
        {
            return Query("MES.usp_FVN_FgHU_LabelData", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@QrList", string.Join(";", qrs));
            });
        }

        /// <summary>
        /// Gọi khi bấm IN tem ghép ở phiếu giao (phiên MES): ghi chứng từ ghép và tách thùng thật nếu cần.
        /// In lại không tạo trùng (cùng chuỗi LOT => trả chứng từ cũ).
        /// </summary>
        [Obsolete("Đường chứng từ giữ chỗ FVN_FgLotCombine đã ngừng: dùng FgDeliveryHuMergeService.ExecuteLine (chứng từ HU chung).")]
        public static DataTable RecordLotCombine(Guid deliverySessionId, IEnumerable<GhepLotItem> selected)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("Thiếu phiên giao hàng.", "deliverySessionId");
            string pairs = string.Join(";", (selected ?? Enumerable.Empty<GhepLotItem>())
                .Where(r => r != null && !string.IsNullOrWhiteSpace(r.MaHang) && !string.IsNullOrWhiteSpace(r.Lot))
                .Select(r => r.MaHang.Trim() + "|" + r.Lot.Trim()));
            if (pairs.Length == 0) throw new InvalidOperationException("Chưa chọn dòng ghép LOT.");
            return Query("MES.usp_FVN_Delivery_RecordFgLotCombine", cmd =>
            {
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId;
                cmd.Parameters.AddWithValue("@Pairs", pairs);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
            });
        }

        /// <summary>Kế hoạch ghép của phiên: mỗi dòng cần ghép kèm Cần / Đủ / Thiếu / số thùng dự kiến tách (migration 291).</summary>
        public static DataTable GetCombinePlan(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("Thiếu phiên giao hàng.", "deliverySessionId");
            return Query("MES.usp_FVN_Delivery_FgCombinePlan", cmd =>
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId);
        }

        /// <summary>QR các thùng phải dán tem mới sau khi tách: thùng mới và thùng gốc đã đổi số lượng.</summary>
        public static IList<string> CartonQrs(IEnumerable<long> combineIds)
        {
            var qrs = new List<string>();
            DataTable t = Query("MES.usp_FVN_FgLotCombine_CartonQrs", cmd =>
                cmd.Parameters.AddWithValue("@FgLotCombineIds", string.Join(";", combineIds)));
            foreach (DataRow r in t.Rows)
            {
                string qr = Convert.ToString(r["QrPayload"]);
                if (!qrs.Contains(qr)) qrs.Add(qr);
            }
            return qrs;
        }

        /// <summary>Ghi nhận tem ghép đã in ra giấy.</summary>
        public static void MarkPrinted(IEnumerable<long> combineIds)
        {
            Query("MES.usp_FVN_FgLotCombine_MarkPrinted", cmd =>
            {
                cmd.Parameters.AddWithValue("@FgLotCombineIds", string.Join(";", combineIds));
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
            });
        }

        /// <summary>
        /// Tạo yêu cầu in tem gốc/in lại cho HU hiện có. REPRINT giữ nguyên QR và bắt buộc ghi
        /// lý do + cách xử lý tem cũ. Cần migration 294; chưa tự động gọi từ form in hiện hữu.
        /// </summary>
        // Backward-compatible FG facade. Shared label lifecycle implementation lives in PCTP.Shared.Labels.
        public static DataTable RequestLabelPrint(
            string qrPayload, string printPurpose, string reprintReason, string previousLabelDisposition,
            long? replacesLabelPrintId, string labelTemplateCode, string labelTemplateVersion,
            int copyCount, string idempotencyKey)
        {
            return PCTP.Shared.Labels.HandlingUnitLabelService.RequestLabelPrint(
                qrPayload, printPurpose, reprintReason, previousLabelDisposition, replacesLabelPrintId,
                labelTemplateCode, labelTemplateVersion, copyCount, idempotencyKey);
        }

        public static void SetLotCombinePrintQr(long combineId, string existingQrPayload, string labelTemplateCode)
        {
            if (combineId <= 0) throw new ArgumentOutOfRangeException("combineId");
            if (string.IsNullOrWhiteSpace(existingQrPayload)) throw new ArgumentException("Thiếu QR tem ghép FG.", "existingQrPayload");
            if (string.IsNullOrWhiteSpace(labelTemplateCode)) throw new ArgumentException("Thiếu mã mẫu tem.", "labelTemplateCode");
            Query("MES.usp_FVN_FgLotCombine_SetPrintQr", cmd =>
            {
                cmd.Parameters.Add("@FgLotCombineId", SqlDbType.BigInt).Value = combineId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = existingQrPayload.Trim();
                cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = labelTemplateCode.Trim();
            });
        }

        public static DataTable RequestLabelPrintForSubject(
            string subjectType, long subjectId, string qrPayload, string printPurpose,
            string reprintReason, string reprintNote, string previousLabelDisposition,
            long? replacesLabelPrintId, string labelTemplateCode, string labelTemplateVersion,
            int copyCount, string idempotencyKey)
        {
            return PCTP.Shared.Labels.HandlingUnitLabelService.RequestLabelPrintForSubject(
                subjectType, subjectId, qrPayload, printPurpose, reprintReason, reprintNote,
                previousLabelDisposition, replacesLabelPrintId, labelTemplateCode,
                labelTemplateVersion, copyCount, idempotencyKey);
        }

        public static DataTable LabelPrintHistoryForSubject(string subjectType, long subjectId)
        {
            return PCTP.Shared.Labels.HandlingUnitLabelService.LabelPrintHistoryForSubject(subjectType, subjectId);
        }

        public static DataTable CompleteLabelPrint(
            long labelPrintId, string printStatus, string printerName, string workstationName, string failureReason)
        {
            return PCTP.Shared.Labels.HandlingUnitLabelService.CompleteLabelPrint(
                labelPrintId, printStatus, printerName, workstationName, failureReason);
        }

        public static DataTable LabelPrintHistory(string qrPayload)
        {
            return PCTP.Shared.Labels.HandlingUnitLabelService.LabelPrintHistory(qrPayload);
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
