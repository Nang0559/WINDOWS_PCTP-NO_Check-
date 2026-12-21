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
        [Obsolete("Đường chứng từ giữ chỗ FVN_FgLotCombine đã ngừng (migration 380): dùng FgDeliveryHuMergeService.ExecuteLine (chứng từ HU chung).")]
        public static DataTable RecordLotCombine(Guid deliverySessionId, IEnumerable<GhepLotItem> selected)
        {
            throw new NotSupportedException("Đường chứng từ giữ chỗ FVN_FgLotCombine đã bị loại bỏ (migration 380). Hãy dùng chứng từ HU chung (FgDeliveryHuMergeService.ExecuteLine) và QR FVN v3.");
        }

        /// <summary>Đã ngừng hỗ trợ (migration 380): kế hoạch ghép legacy FVN_FgLotCombine.</summary>
        [Obsolete("Kế hoạch ghép legacy đã ngừng (migration 380). Dùng MES.usp_FVN_LotPlan_* và chứng từ HU chung.")]
        public static DataTable GetCombinePlan(Guid deliverySessionId)
        {
            throw new NotSupportedException("MES.usp_FVN_Delivery_FgCombinePlan đã bị loại bỏ (migration 380). Dùng MES.usp_FVN_LotPlan_* và chứng từ HU chung.");
        }

        /// <summary>Đã ngừng hỗ trợ (migration 380).</summary>
        [Obsolete("FVN_FgLotCombine đã ngừng (migration 380).")]
        public static IList<string> CartonQrs(IEnumerable<long> combineIds)
        {
            throw new NotSupportedException("MES.usp_FVN_FgLotCombine_CartonQrs đã bị loại bỏ (migration 380).");
        }

        /// <summary>Đã ngừng hỗ trợ (migration 380).</summary>
        [Obsolete("FVN_FgLotCombine đã ngừng (migration 380).")]
        public static void MarkPrinted(IEnumerable<long> combineIds)
        {
            throw new NotSupportedException("MES.usp_FVN_FgLotCombine_MarkPrinted đã bị loại bỏ (migration 380).");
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

        [Obsolete("FVN_FgLotCombine đã ngừng (migration 380).")]
        public static void SetLotCombinePrintQr(long combineId, string existingQrPayload, string labelTemplateCode)
        {
            throw new NotSupportedException("MES.usp_FVN_FgLotCombine_SetPrintQr đã bị loại bỏ (migration 380).");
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
